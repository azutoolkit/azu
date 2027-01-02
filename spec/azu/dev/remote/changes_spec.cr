require "../../../spec_helper"
require "../../../../src/azu/features/features"
require "./signing"

private alias Remote = Azu::Dev::Remote

# Switches that every process would see.
private class SharedStore < Azu::Features::Store
  @states = {} of String => Azu::Features::State

  def get(name : String) : Azu::Features::State?
    @states[name]?
  end

  def put(name : String, state : Azu::Features::State) : Nil
    @states[name] = state
  end

  def delete(name : String) : Nil
    @states.delete(name)
  end
end

private class Site
  getter pair = SignedPair.new
  getter events = [] of Azu::Instrumentation::AuditEvent
  getter ran = [] of String
  # The action of the audit event that cannot be written.
  property unwritable : String?
  getter app : Azu::App
  getter config = Azu::Configuration.new
  getter gate = Channel(Nil).new

  def initialize(edit : Array(String), approver = false)
    config.env = Azu::Environment::Production
    config.host, config.port = "127.0.0.1", 0
    config.database.instrument = false
    config.log = ::Log.for("remote-spec")
    config.on_audit do |event|
      raise "disk full" if event.action == unwritable
      events << event
    end
    config.features.store = SharedStore.new
    config.features.define(:landing, default: true, description: "Changes land")
    settings = Remote::Configuration.new(enabled: true)
    settings.url, settings.host, settings.port = SignedPair::TARGET, "127.0.0.1", 0
    settings.edit = edit
    settings.signed do |people|
      people.asker "ana", pair.ana.line
      people.asker "ben", ben.line
      approver ? people.approver("sam", pair.sam.line) : (people.without_approval = true)
    end
    config.remote_dashboard = settings
    @app = Azu::App.new(config)
    define(app.tasks)
  end

  getter ben = SigningKey.new

  private def define(tasks : Azu::AppTasks) : Nil
    tasks.define("users:unlock", "Lets somebody in again", args: ["email", "why"], needs: ["cache:clear"], remote: true) do |task|
      ran << "unlock #{task["email"]}"
      task.puts "unlocked #{task["email"]}"
    end
    tasks.define("cache:clear") { ran << "clear" }
    tasks.define("users:erase") { ran << "erase" }
    tasks.define("breaks", remote: true) { raise "password=hunter2hunter2 was refused" }
    tasks.define("slow", remote: true) { gate.receive }
  end

  def listener : Remote::Listener
    app.remote_dashboard || raise "no listener"
  end

  def ask(method : String, path : String, token : String, body : String? = nil, key : SigningKey = pair.session) : {Int32, JSON::Any}
    headers = HTTP::Headers{"Authorization" => "DPoP #{token}", "DPoP" => key.proof(method, "#{SignedPair::TARGET}/#{listener.server.instance}#{path}", token)}
    answer = HTTP::Client.exec(method, "http://#{listener.address}#{path}", headers, body)
    {answer.status_code, answer.headers["Content-Type"]?.try(&.includes?("json")) ? JSON.parse(answer.body) : JSON::Any.new(answer.body)}
  end

  # Starts a session in edit mode.
  def enter(minutes = 30) : String
    token = pair.entry_token(pair.edit_entry(minutes))
    ask("POST", "/session", token)[0].should eq 201
    token
  end

  # Asks for a change, and answers its id and the document to sign.
  def prepare(token : String, **input) : {String, String}
    status, answer = ask("POST", "/dev-dashboard/changes", token, input.to_json)
    {status, answer["message"]?}.should eq({201, nil})
    {answer["id"].as_s, answer["document"].as_s}
  end

  def sign(token : String, id : String, signature : String) : {Int32, JSON::Any}
    ask("POST", "/dev-dashboard/changes/#{id}/signature", token, signature)
  end

  def actions : Array(String?)
    events.map(&.action)
  end
end

private def with_site(edit = ["tasks", "flags"], approver = false, &)
  site = Site.new(edit, approver)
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
    site.gate.close
    site.app.stop
    ended.receive
  end
end

private def refusal(answer : {Int32, JSON::Any}) : {Int32, String}
  {answer[0], answer[1]["error"].as_s}
end

private def facts(document : String) : Hash(String, String)
  JSON.parse(document)["facts"].as_a.to_h { |fact| {fact[0].as_s, fact[1].as_s} }
end

private UNLOCK = {kind: "tasks", name: "users:unlock", arguments: ["email=ada@example.com"]}

describe Azu::Dev::Remote::Changes do
  it "runs a task after the person signed what it would do, and writes both down" do
    with_site do |site|
      token = site.enter
      id, document = site.prepare(token, **UNLOCK)
      facts(document).should eq({"Task" => "users:unlock", "What it does" => "Lets somebody in again", "Runs first" => "cache:clear",
                                 "email" => "ada@example.com", "Arguments left out" => "why"})
      said = JSON.parse(document)
      {said["url"], said["person"], said["environment"], said["instance"], said["reason"], said["jkt"], said["key"]}.should eq(
        {SignedPair::TARGET, "ana", "production", site.listener.server.instance, "Checkout answers 500", site.pair.session.jkt, site.pair.ana.fingerprint})
      (said["ends_at"].as_i64 - said["asked_at"].as_i64).should eq 120
      site.ran.should be_empty
      site.ask("GET", "/dev-dashboard/changes/#{id}", token)[1]["state"].should eq "waiting"

      status, answer = site.sign(token, id, site.pair.signature(document))
      {status, answer["state"], answer["output"]}.should eq({200, "done", "unlocked ada@example.com\n"})
      site.ran.should eq ["clear", "unlock ada@example.com"]

      site.actions.should eq ["dashboard.session_start", "dashboard.change", "dashboard.change_result"]
      before, after = site.events[1], site.events[2]
      {before.outcome.to_s, after.outcome.to_s, after.error_code}.should eq({"Pending", "Succeeded", nil})
      details = before.details
      {details["kind"], details["what"], details["change"], details["signed_by"], details["signed_key"], details["reason"]}.should eq(
        {"tasks", "users:unlock email=ada@example.com", id, "ana", site.pair.ana.fingerprint, "Checkout answers 500"})
      {before.principal.try(&.id), before.request_id}.should eq({"ana", said["session"].as_s})
    end
  end

  it "makes a change one time, and only for a signature on exactly this one" do
    with_site do |site|
      token = site.enter
      _, other = site.prepare(token, kind: "tasks", name: "breaks")
      id, document = site.prepare(token, **UNLOCK)
      pair = site.pair
      {"another person's key"        => pair.signature(document, by: site.ben),
       "a stranger's key"            => pair.signature(document, by: SigningKey.new),
       "the signature of another"    => pair.signature(other),
       "a changed document"          => pair.signature(document.sub("ada@", "eve@")),
       "a signature for an entry"    => pair.signature(document, namespace: "azu-dashboard-entry"),
       "a signature for Git"         => pair.signature(document, namespace: "git"),
       "nothing"                     => "",
       "something that is no base64" => "???",
      }.each { |what, signature| {what, refusal(site.sign(token, id, signature))}.should eq({what, {403, "not_signed"}}) }
      site.ran.should be_empty
      site.actions.should eq ["dashboard.session_start"]

      site.sign(token, id, pair.signature(document))[0].should eq 200
      refusal(site.sign(token, id, pair.signature(document))).should eq({409, "over"})
      site.ran.should eq ["clear", "unlock ada@example.com"]
    end
  end

  it "makes nothing that was taken back, replaced or left too long" do
    with_site do |site|
      token = site.enter
      id, document = site.prepare(token, **UNLOCK)
      site.ask("DELETE", "/dev-dashboard/changes/#{id}", token)[1]["state"].should eq "withdrawn"
      refusal(site.sign(token, id, site.pair.signature(document))).should eq({409, "over"})

      replaced, old = site.prepare(token, **UNLOCK)
      late, document = site.prepare(token, **UNLOCK)
      site.ask("GET", "/dev-dashboard/changes/#{replaced}", token)[1]["state"].should eq "expired"
      refusal(site.sign(token, replaced, site.pair.signature(old))).should eq({409, "over"})

      change = site.listener.server.changes.find(site.listener.server.sessions.@open.first, late).not_nil!
      change.ends_at = Time.utc - 1.second
      site.ask("GET", "/dev-dashboard/changes/#{late}", token)[1]["state"].should eq "expired"
      refusal(site.sign(token, late, site.pair.signature(document))).should eq({409, "over"})
      site.ran.should be_empty
    end
  end

  it "makes no change that is not in the audit log" do
    with_site do |site|
      token = site.enter
      id, document = site.prepare(token, **UNLOCK)
      site.unwritable = "dashboard.change"
      refusal(site.sign(token, id, site.pair.signature(document))).should eq({503, "audit_failed"})
      site.unwritable = nil
      refusal(site.sign(token, id, site.pair.signature(document))).should eq({409, "over"})
      site.ask("GET", "/dev-dashboard/changes/#{id}", token)[1]["state"].should eq "failed"
      site.ran.should be_empty
    end
  end

  it "gives a session that only looks nothing to change, whatever the app allows" do
    with_site do |site|
      token = site.pair.entry_token
      site.ask("POST", "/session", token)[0].should eq 201
      refusal(site.ask("POST", "/dev-dashboard/changes", token, UNLOCK.to_json)).should eq({403, "read_only"})
      page = site.ask("GET", "/dev-dashboard", token)[1].as_s
      page.should contain "Read-only for ana"
      page.should_not match(/<button[^>]*data-action='(task-run|flag-switch)'/)
    end
  end

  it "has buttons in edit mode for what may be changed, and for nothing else" do
    with_site do |site|
      page = site.ask("GET", "/dev-dashboard", site.enter)[1].as_s
      page.should match(/EDIT MODE.*ana may ask for changes of tasks, flags/m)
      page.scan(/data-task='([^']+)'/).map(&.[1]).sort!.should eq ["breaks", "slow", "users:unlock"]
      page.should match(/data-action='flag-switch'[^>]*data-name='landing'/)
      {"flag-new", "setting-edit", "azd-setting"}.each { |tool| page.should_not match(/(data-action|id)='#{tool}'/) }
    end
    with_site(["flags"]) do |site|
      token = site.enter
      site.ask("GET", "/dev-dashboard", token)[1].as_s.should_not contain "data-task="
      refusal(site.ask("POST", "/dev-dashboard/changes", token, UNLOCK.to_json)).should eq({409, "not_possible"})
    end
  end

  it "lets nobody into edit mode where nothing may be changed" do
    with_site([] of String) do |site|
      refusal(site.ask("POST", "/session", site.pair.entry_token(site.pair.edit_entry))).should eq({403, "edit_off"})
      site.ask("POST", "/session", site.pair.entry_token)[0].should eq 201
    end
  end

  it "has one person in edit mode at a time" do
    with_site do |site|
      site.enter
      key = SigningKey.new
      token = site.pair.entry_token(site.pair.edit_entry(jkt: key.jkt), by: site.ben)
      refusal(site.ask("POST", "/session", token, key: key)).should eq({409, "busy"})
      looking = site.pair.entry_token(site.pair.entry(jkt: key.jkt), by: site.ben)
      site.ask("POST", "/session", looking, key: key)[0].should eq 201
      # a change is the session's that asked for it
      id, _ = site.prepare(site.pair.entry_token(site.pair.edit_entry).tap { |token| site.ask("POST", "/session", token) }, **UNLOCK)
      refusal(site.ask("GET", "/dev-dashboard/changes/#{id}", looking, key: key)).should eq({403, "read_only"})
    end
  end

  it "refuses tasks that do not say they may run from here, and arguments they do not have" do
    with_site do |site|
      token = site.enter
      {
        {kind: "tasks", name: "users:erase", arguments: [] of String},
        {kind: "tasks", name: "cache:clear", arguments: [] of String},
        {kind: "tasks", name: "nope", arguments: [] of String},
        {kind: "tasks", name: "users:unlock", arguments: ["ada@example.com"]},
        {kind: "tasks", name: "users:unlock", arguments: ["force=yes"]},
        {kind: "tasks", name: "users:unlock", arguments: ["email=a", "email=b"]},
        {kind: "tasks", name: "users:unlock", arguments: ["email=#{"x" * 30_000}"]},
        {kind: "sql", name: "users:unlock", arguments: [] of String},
      }.each { |input| {input, refusal(site.ask("POST", "/dev-dashboard/changes", token, input.to_json))}.should eq({input, {409, "not_possible"}}) }
      {"", "[]", "{", "{}"}.each { |text| refusal(site.ask("POST", "/dev-dashboard/changes", token, text)).should eq({409, "not_possible"}) }
      {"", "/", "/x", "/x/signature"}.each { |rest| site.ask("GET", "/dev-dashboard/changes#{rest}", token)[0].should eq 404 }
    end
  end

  it "says that a task failed, without the values in its message" do
    with_site do |site|
      token = site.enter
      id, document = site.prepare(token, kind: "tasks", name: "breaks")
      answer = site.sign(token, id, site.pair.signature(document))[1]
      answer["state"].should eq "failed"
      answer["message"].as_s.should_not contain "hunter2"
      {site.events.last.outcome.to_s, site.events.last.error_code}.should eq({"Failed", "Exception"})
    end
  end

  it "answers while a long task runs, and makes no other change meanwhile" do
    with_site do |site|
      token = site.enter
      id, document = site.prepare(token, kind: "tasks", name: "slow")
      site.sign(token, id, site.pair.signature(document))[1]["state"].should eq "running"
      other, waiting = site.prepare(token, **UNLOCK)
      refusal(site.sign(token, other, site.pair.signature(waiting))).should eq({409, "busy"})
      site.gate.send(nil)
      wait_until { site.ask("GET", "/dev-dashboard/changes/#{id}", token)[1]["state"] == "done" }.should be_true
      site.actions.last.should eq "dashboard.change_result"
      site.sign(token, other, site.pair.signature(waiting))[1]["state"].should eq "done"
    end
  end

  it "does not make later what the app was too busy to begin" do
    with_site do |site|
      token = site.enter
      id, document = site.prepare(token, **UNLOCK)
      session = site.listener.server.sessions.@open.first
      changes = site.listener.server.changes
      change = changes.find(session, id).not_nil!
      start = Remote::Start.new(change.plan.work)
      expect_raises(Remote::NotChanged, "was not made") { start.wait(1.millisecond) }
      start.call
      site.ran.should be_empty
    end
  end

  it "waits for what began, however long it takes" do
    gate = Channel(Nil).new
    run = Azu::Dev::TaskRun.new("1", "slow")
    start = Remote::Start.new(-> { gate.receive; run })
    spawn { start.call }
    Fiber.yield
    spawn { sleep 20.milliseconds; gate.send(nil) }
    start.wait(1.millisecond).should be run
  end

  it "makes nothing for a session that ended while the signature was on its way" do
    with_site do |site|
      token = site.enter
      id, document = site.prepare(token, **UNLOCK)
      session = site.listener.server.sessions.@open.first
      change = site.listener.server.changes.find(session, id).not_nil!
      site.listener.server.sessions.end(session, "revoked")
      expect_raises(Remote::NotChanged, "session has ended") { site.listener.server.changes.make(session, change, site.pair.signature(document)) }
      site.ran.should be_empty
      site.actions.should_not contain "dashboard.change"
    end
  end

  it "switches a flag for everyone, and not when it changed since it was shown" do
    with_site do |site|
      token = site.enter
      id, document = site.prepare(token, kind: "flags", name: "landing", to: "off")
      facts(document).should eq({"Flag" => "landing", "What it does" => "Changes land", "Now" => "on, decided by its default", "Becomes" => "off for everyone"})
      site.config.features.active?(:landing).should be_true
      site.sign(token, id, site.pair.signature(document))[1]["state"].should eq "done"
      site.config.features.active?(:landing).should be_false

      id, document = site.prepare(token, kind: "flags", name: "landing", to: "reset")
      site.config.features.switch(:landing, true)
      refusal(site.sign(token, id, site.pair.signature(document))).should eq({409, "not_possible"})
      site.ask("GET", "/dev-dashboard/changes/#{id}", token)[1]["message"].as_s.should contain "changed since"

      {"nope" => "on", "landing" => "sideways"}.each do |name, to|
        refusal(site.ask("POST", "/dev-dashboard/changes", token, {kind: "flags", name: name, to: to}.to_json)).should eq({409, "not_possible"})
      end
      site.config.features.store = Azu::Features::Store::Memory.new
      answer = site.ask("POST", "/dev-dashboard/changes", token, {kind: "flags", name: "landing", to: "on"}.to_json)
      answer[1]["message"].as_s.should contain "memory of one process"
    end
  end

  it "wants an approver's signature where the app names approvers, and longer time for it" do
    with_site(approver: true) do |site|
      pair = site.pair
      token = pair.token(pair.approval(minutes: 30, scope: "dashboard:observe dashboard:edit"))
      site.ask("POST", "/session", token)[0].should eq 201
      id, document = site.prepare(token, **UNLOCK)
      said = JSON.parse(document)
      (said["ends_at"].as_i64 - said["asked_at"].as_i64).should eq 900
      {pair.ana, site.ben}.each { |key| refusal(site.sign(token, id, pair.signature(document, by: key))).should eq({403, "not_signed"}) }
      site.sign(token, id, pair.signature(document, by: pair.sam))[1]["state"].should eq "done"
      {site.events.last.principal.try(&.id), site.events.last.details["signed_by"]}.should eq({"ana", "sam"})
      refusal(site.ask("POST", "/session", pair.token(pair.approval(minutes: 31, scope: "dashboard:observe dashboard:edit")))).should eq({401, "invalid_token"})
    end
  end

  it "takes an entry for edit mode only in its own version, and for half an hour" do
    with_site do |site|
      pair = site.pair
      {pair.edit_entry(31), pair.edit_entry(v: 1), pair.edit_entry(scope: "dashboard:edit"), pair.edit_entry(scope: "dashboard:observe"),
       pair.entry(v: 2)}.each do |entry|
        {entry, refusal(site.ask("POST", "/session", pair.entry_token(entry)))}.should eq({entry, {401, "invalid_token"}})
      end
    end
  end

  it "wants a touch for each change when it was told to" do
    settings = Remote::Configuration.new(enabled: true)
    settings.url = SignedPair::TARGET
    hardware = SigningKey.new(hardware: true)
    settings.signed { |people| people.asker "ana", hardware.line; people.without_approval = true; people.require_touch = true }
    pair = SignedPair.new
    grant = settings.approvals.not_nil!.grant(pair.entry_token(pair.edit_entry, by: hardware)).not_nil!
    signer = ->(touched : Bool) { settings.approvals.not_nil!.signer_of("x", pair.signature("x", by: hardware, touched: touched), grant).try(&.name) }
    {signer.call(true), signer.call(false)}.should eq({"ana", nil})
  end

  it "says at boot what may not be in the list of changes" do
    settings = Remote::Configuration.new(enabled: true)
    settings.url = SignedPair::TARGET
    settings.signed { |people| people.asker "ana", SigningKey.new.line; people.without_approval = true }
    settings.edit = ["tasks", "flags"]
    settings.problem.should be_nil
    settings.edit = ["tasks", "everything"]
    settings.problem.to_s.should contain %(tasks, flags (got "everything"))
    settings.edit = ["tasks"]
    settings.oauth("https://id.example.com", "ledger", "secret")
    settings.problem.to_s.should contain "needs people who can sign"
  end
end
