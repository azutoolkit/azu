require "../../spec_helper"
require "../../../src/azu/dev/remote/remote"

private alias Remote = Azu::Dev::Remote

private TARGET = "https://ledger-production.example.com"
private MARK   = "s3cr3tMARKER"

# Answers for the tokens it was told about, as `/oauth/introspect` does.
private class Authority
  getter asked = 0
  getter credentials = [] of String?
  property? down = false
  getter port : Int32
  @answers = {} of String => String

  def initialize
    @server = HTTP::Server.new do |context|
      @asked += 1
      @credentials << context.request.headers["Authorization"]?
      token = URI::Params.parse(context.request.body.try(&.gets_to_end) || "")["token"]?
      context.response.status_code = 500 if down?
      context.response.print(@answers[token]? || %({"active":false}))
    end
    @port = @server.bind_tcp("127.0.0.1", 0).port
    spawn { @server.listen unless @server.closed? }
  end

  def approve(token : String, **claims) : Nil
    given = {active: true, sub: "user-1", username: "Ada", scope: "dashboard:observe", aud: TARGET, exp: 1.hour.from_now.to_unix, cnf: {jkt: "key-1"}}
    @answers[token] = given.merge(claims).to_json
  end

  def revoke(token : String) : Nil
    @answers.delete(token)
  end

  def close : Nil
    @server.close
  end
end

private struct BoomRequest
  include Azu::Request
end

private struct BoomEndpoint
  include Azu::Endpoint(BoomRequest, Azu::Response::Empty)

  def call : Azu::Response::Empty
    raise "token=#{MARK} was refused"
  end
end

private class Site
  getter authority = Authority.new
  getter events = [] of Azu::Instrumentation::AuditEvent
  property? audit_broken = false
  getter app : Azu::App
  getter config : Azu::Configuration

  def initialize
    @config = Azu::Configuration.new
    @config.env = Azu::Environment::Production
    @config.host, @config.port = "127.0.0.1", 0
    @config.database.instrument = false
    @config.log = ::Log.for("remote-spec")
    @config.on_audit do |event|
      raise "disk full" if audit_broken?
      events << event
    end
    settings = Remote::Configuration.new(enabled: true)
    settings.url, settings.host, settings.port = TARGET, "127.0.0.1", 0
    settings.authority, settings.client_id, settings.client_secret = "http://127.0.0.1:#{@authority.port}", "ledger", "app-secret"
    # what Authly's check does with the key, without the signature
    settings.verifier = ->(request : HTTP::Request, _token : String, claims : Hash(String, JSON::Any)) do
      raise "bad proof" unless request.headers["DPoP"]? == Azu::Auth::DPoP.bound_key(claims)
    end
    @config.remote_dashboard = settings
    @app = Azu::App.new(@config)
    @app.router.get("/boom/:id", BoomEndpoint.new)
  end

  def listener : Remote::Listener
    @app.remote_dashboard || raise "no listener"
  end

  def ask(method : String, path : String, token : String? = "good", proof : String? = "key-1") : HTTP::Client::Response
    headers = HTTP::Headers.new
    token.try { |value| headers["Authorization"] = "DPoP #{value}" }
    proof.try { |value| headers["DPoP"] = value }
    HTTP::Client.exec(method, "http://#{listener.address}#{path}", headers)
  end

  def visit(path : String) : Nil
    HTTP::Client.get("http://#{@app.address}#{path}", HTTP::Headers{"Cookie" => "sid=#{MARK}"})
  end

  def start : HTTP::Client::Response
    @authority.approve("good")
    ask("POST", "/session")
  end
end

private def with_site(&)
  site = Site.new
  ended = Channel(Nil).new(1)
  spawn do
    site.app.start(defaults: true, signals: false, teardown: false)
  ensure
    ended.send(nil)
  end
  wait_until { site.app.running? && site.app.address && site.app.remote_dashboard }.should be_true
  begin
    yield site
  ensure
    site.app.stop
    ended.receive
    site.authority.close
    Azu::JobStore.instance.clear
  end
end

private def error_of(response : HTTP::Client::Response) : {Int32, String}
  {response.status_code, JSON.parse(response.body)["error"].as_s}
end

describe Azu::Dev::Remote do
  it "shows the dashboard to a person whose approval holds, and nothing on the site's own port" do
    with_site do |site|
      session = site.start
      session.status_code.should eq 201
      answer = JSON.parse(session.body)
      answer["person"].should eq "Ada"
      answer["environment"].should eq "production"

      page = site.ask("GET", "/dev-dashboard")
      page.status_code.should eq 200
      page.headers["Cache-Control"].should eq "no-store"
      page.body.should match(/id='azd-remote'.*PRODUCTION.*Read-only for Ada/m)
      site.authority.credentials.uniq.should eq ["Basic #{Base64.strict_encode("ledger:app-secret")}"]

      HTTP::Client.get("http://#{site.app.address}/dev-dashboard").status_code.should eq 404
      JSON.parse(site.ask("GET", Remote::Server::WELL_KNOWN, nil, nil).body)["instance"].should eq answer["instance"]
    end
  end

  it "refuses a token that is missing, unknown, another deployment's, an agent's, without the scope or without a key" do
    with_site do |site|
      site.start.status_code.should eq 201
      site.authority.approve("staging", aud: "https://ledger-staging.example.com")
      site.authority.approve("agent", act: {sub: "agent:1"})
      site.authority.approve("other-scope", scope: "openid")
      site.authority.approve("expired", exp: 1.minute.ago.to_unix)
      site.authority.approve("bearer", cnf: nil)

      {nil, "unknown", "staging", "agent", "other-scope", "expired", "bearer", "x" * 5000}.each do |token|
        {token, error_of(site.ask("POST", "/session", token))}.should eq({token, {401, "invalid_token"}})
        site.ask("GET", "/dev-dashboard", token).status_code.should eq 401
      end
      {nil, "key-2"}.each { |proof| error_of(site.ask("GET", "/dev-dashboard", "good", proof)).should eq({401, "invalid_dpop_proof"}) }
      site.listener.server.sessions.size.should eq 1
    end
  end

  it "asks for a session first, and has no page but the listed ones" do
    with_site do |site|
      site.authority.approve("good")
      error_of(site.ask("GET", "/dev-dashboard")).should eq({409, "no_session"})
      site.start
      {"/dev-dashboard/errors.json", "/dev-dashboard/traces.json", "/dev-dashboard/catalog.json", "/dev-dashboard/mermaid.js"}.each do |path|
        {path, site.ask("GET", path).status_code}.should eq({path, 200})
      end
      {"sql", "data", "cql", "tasks/run", "settings", "features", "panels/run", "mailbox/receive", "mailbox/again"}.each do |tool|
        {tool, site.ask("POST", "/dev-dashboard/#{tool}").status_code}.should eq({tool, 404})
      end
      {"csrf.json", "example.json", "mail/preview?name=x", "mailbox/mail?id=1", "tasks/runs/1"}.each do |tool|
        {tool, site.ask("GET", "/dev-dashboard/#{tool}").status_code}.should eq({tool, 404})
      end
      site.ask("GET", "/boom/1").status_code.should eq 404
    end
  end

  it "lets go of a revoked session within the time an answer is believed" do
    with_site do |site|
      site.start
      with_fake_clock do |clock|
        site.listener.server.forget
        site.ask("POST", "/session").status_code.should eq 201
        site.ask("GET", "/dev-dashboard").status_code.should eq 200
        site.authority.revoke("good")
        clock.advance(14.seconds)
        site.ask("GET", "/dev-dashboard").status_code.should eq 200
        clock.advance(1.second)
        site.ask("GET", "/dev-dashboard").status_code.should eq 401
        site.listener.server.sessions.size.should eq 0
        Azu::Dev::Observation.watching?.should be_false
        site.events.last.error_code.should eq "revoked"
      end
    end
  end

  it "shows nothing while Authority does not answer" do
    with_site do |site|
      site.start
      site.listener.server.forget
      site.authority.down = true
      error_of(site.ask("GET", "/dev-dashboard")).should eq({503, "authority_unavailable"})
    end
  end

  it "asks Authority once for the requests of a page" do
    with_site do |site|
      site.start
      5.times { site.ask("GET", "/dev-dashboard/errors.json") }
      site.authority.asked.should eq 1
    end
  end

  it "starts no session that is not in the audit log" do
    with_site do |site|
      site.audit_broken = true
      error_of(site.start).should eq({503, "audit_failed"})
      Azu::Dev::Observation.watching?.should be_false
      site.audit_broken = false
      site.start.status_code.should eq 201
      site.ask("DELETE", "/session").status_code.should eq 204
      site.events.map { |event| {event.action, event.principal.try(&.id), event.error_code} }.should eq [
        {"dashboard.session_start", "user-1", nil}, {"dashboard.session_end", "user-1", "left"},
      ]
    end
  end

  it "has room for so many people, and one session for each" do
    with_site do |site|
      site.start
      site.authority.approve("again")
      site.ask("POST", "/session", "again").status_code.should eq 201
      site.listener.server.sessions.size.should eq 1
      site.events.last(2).map(&.error_code).should contain "replaced"

      site.authority.approve("second", sub: "user-2")
      site.authority.approve("third", sub: "user-3")
      site.ask("POST", "/session", "second").status_code.should eq 201
      error_of(site.ask("POST", "/session", "third")).should eq({409, "busy"})
    end
  end

  it "ends what is over, and collects for as long as somebody looks" do
    with_site do |site|
      site.visit("/boom/1")
      Azu::Dev::TraceStore.instance.traces.should be_empty
      site.start
      site.visit("/boom/1")
      wait_until { !Azu::Dev::TraceStore.instance.traces.empty? }.should be_true

      with_fake_clock do |clock|
        site.listener.server.sessions.sweep
        site.listener.server.sessions.size.should eq 1
        clock.advance(site.config.remote_dashboard.idle)
        site.listener.server.sessions.sweep
      end
      site.listener.server.sessions.size.should eq 0
      Azu::Dev::TraceStore.instance.traces.should be_empty
      site.events.last.error_code.should eq "idle"
    end
  end

  it "gives no value a visitor sent to whoever looks" do
    with_site do |site|
      site.visit("/boom/#{MARK}?token=#{MARK}") # before the session: errors are kept already
      site.start
      site.visit("/boom/#{MARK}?token=#{MARK}")
      errors = site.ask("GET", "/dev-dashboard/errors.json")
      id = JSON.parse(errors.body)[0]["latest_id"].as_s
      trace = JSON.parse(site.ask("GET", "/dev-dashboard/traces.json").body)["traces"][0]["id"].as_s
      bodies = [errors.body] + {"", "/errors/#{id}", "/errors/#{id}.json", "/traces.json", "/traces/#{trace}", "/traces/#{trace}.json", "/catalog.json"}.map do |path|
        response = site.ask("GET", "/dev-dashboard#{path}")
        {path, response.status_code}.should eq({path, 200})
        response.body
      end.to_a
      # the drawer of each box on the architecture map
      boxes = bodies[1].scan(/data-box=['"]([^'"]+)['"]/).map(&.[1]).uniq!
      boxes.should_not be_empty
      boxes.first(20).each do |box|
        {"catalog/box", "catalog/box.json"}.each do |path|
          response = site.ask("GET", "/dev-dashboard/#{path}?#{URI::Params.encode({name: HTML.unescape(box)})}")
          {box, response.status_code}.should eq({box, 200})
          {"rest-try", "browse-table", "mail/preview"}.each { |tool| response.body.should_not contain tool }
          bodies << response.body
        end
      end
      bodies.each { |body| body.scan(/.{0,60}#{MARK}.{0,20}/).map(&.[0]).should be_empty }
      bodies.join.should contain "/boom/[value]"
    end
  end

  it "goes away with the app and with the switch" do
    site = with_site do |running|
      running.start
      running.config.remote_dashboard.disable
      running.ask("GET", "/dev-dashboard").status_code.should eq 404
      running
    end
    site.app.remote_dashboard.should be_nil
    Azu::Dev::Observation.enabled?.should be_false
    site.events.last.action.should eq "dashboard.session_end"
  end

  describe "at boot" do
    it "listens nowhere unless the process was told to" do
      Azu::Configuration.new.remote_dashboard.enabled?.should be_false
      config = Azu::Configuration.new
      config.env = Azu::Environment::Production
      config.check_boot
      Azu::App.new(config).chain.any?(Azu::Handler::PerformanceMonitor).should be_false
    end

    {
      "an address anyone can reach"          => {->(s : Remote::Configuration) { s.host = "0.0.0.0" }, /others can reach/},
      "a public address"                     => {->(s : Remote::Configuration) { s.host = "203.0.113.7" }, /others can reach/},
      "a private address without TLS"        => {->(s : Remote::Configuration) { s.host = "10.0.0.5" }, /TLS_CERT/},
      "a name"                               => {->(s : Remote::Configuration) { s.host = "example.com" }, /must be an address/},
      "no name of its own"                   => {->(s : Remote::Configuration) { s.url = "" }, /REMOTE_DASHBOARD_URL/},
      "a deployment over plain http"         => {->(s : Remote::Configuration) { s.url = "http://ledger.example.com" }, /REMOTE_DASHBOARD_URL/},
      "an Authority over plain http"         => {->(s : Remote::Configuration) { s.authority = "http://auth.example.com" }, /REMOTE_DASHBOARD_AUTHORITY/},
      "no credentials to ask Authority with" => {->(s : Remote::Configuration) { s.client_secret = "" }, /CLIENT_SECRET/},
      "nobody to check a proof"              => {->(s : Remote::Configuration) { s.verifier = nil }, /authly/},
    }.each do |what, (change, message)|
      it "refuses #{what}" do
        site = Site.new
        change.call(site.config.remote_dashboard)
        expect_raises(Azu::Configuration::BootError, message) { site.config.check_boot }
      ensure
        site.try(&.authority.close)
      end
    end

    it "refuses an app that would not record who looks, and development" do
      site = Site.new
      site.config.check_boot
      site.config.env = Azu::Environment::Development
      expect_raises(Azu::Configuration::BootError, /deployed app/) { site.config.check_boot }
      site.config.env = Azu::Environment::Production
      site.config.clear_observability_hooks!
      expect_raises(Azu::Configuration::BootError, /on_audit/) { site.config.check_boot }
    ensure
      site.try(&.authority.close)
    end

    it "keeps its secret out of what it prints of itself" do
      settings = Remote::Configuration.new
      settings.client_secret = MARK
      settings.inspect.should_not contain MARK
    end
  end
end
