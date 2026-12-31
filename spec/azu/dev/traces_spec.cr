require "../../spec_helper"
require "sqlite3"
require "../../../src/azu/cql"
require "../../../src/azu/dev/dev"
require "../../support/integration_helpers"

include IntegrationHelpers

private DB_FILE = File.tempname("azu_traces_spec", ".db")
private SECRET  = "s3cr3t-value-nobody-may-see"

TracesSpecDB = Azu::CQL.schema(:traces_spec, "sqlite3://#{DB_FILE}") do
  table :notes do
    primary :id, Int64
    column :title, String
  end
end
# Declaring a schema gives it to the dashboard, where the specs of the other files expect no database.
Azu::QueryStore.instance.adapter = nil

private alias Trace = Azu::Dev::Trace

private def store : Azu::Dev::TraceStore
  Azu::Dev::TraceStore.instance
end

# A request through the monitor; the block is the rest of the chain.
private def request(path : String = "/notes", method : String = "GET", headers : HTTP::Headers = HTTP::Headers.new, body : String? = nil,
                    before : Array(HTTP::Handler) = [] of HTTP::Handler, &work : HTTP::Server::Context ->) : Trace
  chain = before + [Azu::Handler::PerformanceMonitor.new(Azu::PerformanceMetrics.new)] of HTTP::Handler
  chain.each_cons_pair { |handler, following| handler.next = following }
  chain.last.next = work
  context, _io = create_context(method, path, headers, body)
  begin
    chain.first.call(context)
  rescue
  end
  store.traces.first
end

private def query(sql : String, error : String? = nil) : Nil
  Azu::QueryStore.instance.record_query(sql, [] of String, 0.1, 1_i64, error, nil, nil, nil, nil, nil, nil, Fiber.current.object_id)
end

private def page(path : String, headers : HTTP::Headers = HTTP::Headers{"Host" => "localhost:4000"}) : {Int32, String}
  context, io = create_context("GET", "/dev-dashboard#{path}", headers)
  Azu::Handler::DevDashboard.new(metrics: Azu::PerformanceMetrics.new).call(context)
  context.response.close
  {context.response.status_code, HTTP::Client::Response.from_io(io.rewind).body}
end

describe Azu::Dev::Traces do
  around_each do |example|
    store.clear
    Azu::QueryStore.instance.clear
    Azu::JobStore.instance.clear
    with_azu_env(Azu::Environment::Development) { example.run }
  ensure
    settings = Azu.current_config.traces
    settings.payloads = false
    settings.enabled = true
    store.clear
    Azu::ErrorStore.instance.clear
    Azu::JobStore.instance.clear
  end

  it "keeps what a request did, in order, with what ran within what" do
    Azu::CQL::Instrumentor.install # another file's specs may have taken it out
    TracesSpecDB.notes.create!
    cache = Azu::Cache::MemoryStore.new
    trace = request("/notes?page=2") do |context|
      cache.get("notes")
      Azu::Instrumentation.cache("notes", "get", "memory") { nil }
      TracesSpecDB.transaction do
        TracesSpecDB.insert.into(:notes).values(title: "one").commit
      end
      context.response.status_code = 201
    end

    trace.name.should eq "GET /notes?page=2"
    trace.status.should eq 201
    trace.spans.map(&.source).should eq [Trace::Source::Cache, Trace::Source::Transaction, Trace::Source::Sql]
    trace.spans.map(&.depth).should eq [0, 0, 1]
    trace.spans[0].name.should eq "get notes"
    trace.spans[0].detail.should eq "memory, miss"
    trace.spans[2].name.should eq "INSERT notes"
    trace.spans.each { |span| span.start.should be >= 0.0 }
    trace.spans.max_of(&.finish).should be <= trace.duration.not_nil! + 1
  ensure
    File.delete?(DB_FILE)
  end

  it "does not mix requests that run at the same time" do
    done = Channel(Nil).new
    8.times do |number|
      spawn do
        request("/r/#{number}") do |_context|
          4.times { query("SELECT * FROM t#{number}"); Fiber.yield }
        end
        done.send nil
      end
    end
    8.times { done.receive }

    store.traces.size.should eq 8
    store.traces.each do |trace|
      trace.spans.map(&.name).should eq ["SELECT t#{trace.path.split('/').last}"] * 4
    end
  end

  it "marks a statement that ran again and again, and no write" do
    trace = request do |_context|
      3.times { |id| query("SELECT * FROM users WHERE id = #{id}") }
      3.times { |id| query("INSERT INTO visits (id) VALUES (#{id})") }
      query("SELECT * FROM posts")
    end
    trace.spans.select(&.repeated?).map(&.name).uniq!.should eq ["SELECT users"]
    trace.spans.count(&.repeated?).should eq 3
  end

  it "finds the request of a fiber that took its context along, and no other" do
    trace = request(headers: HTTP::Headers{"X-Request-ID" => "req-9"}) do |context|
      done = Channel(Nil).new
      spawn do
        Azu::RequestContext.with("req-9", method: "GET", path: "/notes") { query("SELECT * FROM taken") }
        done.send nil
      end
      spawn do
        query("SELECT * FROM alone")
        done.send nil
      end
      2.times { done.receive }
      context.response.status_code = 200
    end
    trace.spans.map(&.name).should eq ["SELECT taken"]
  end

  it "has a trace for a job, tied to the request that enqueued it" do
    asked = request(headers: HTTP::Headers{"X-Request-ID" => "req-1"}) { |_context| query("SELECT * FROM users") }
    jobs = Azu::JobStore.instance
    jobs.note_enqueued("j1", "mail", "WelcomeJob", "req-1")
    jobs.record("j1", "mail", "running", "WelcomeJob", "req-1")
    query("SELECT * FROM letters")
    jobs.record("j1", "mail", "failed", duration_ms: 3.0, error: "IO::Error: gone")
    query("SELECT * FROM later")

    job = store.traces.first
    job.kind.job?.should be_true
    job.name.should eq "WelcomeJob"
    job.duration.should eq 3.0
    job.error.should eq "IO::Error: gone"
    job.spans.map(&.name).should eq ["SELECT letters"]

    status, html = page("/traces/#{asked.id}")
    status.should eq 200
    html.should contain "WelcomeJob"
    html.should contain "/dev-dashboard/traces/#{job.id}"
  end

  it "says which exception failed a request, answered or not" do
    request { |_context| raise ArgumentError.new(SECRET) }.error.should eq "ArgumentError"

    rescuer = Azu::Handler::Rescuer.new
    rescuer.next = ->(_context : HTTP::Server::Context) { raise KeyError.new(SECRET) }
    answered = request { |context| rescuer.call(context) }
    answered.status.should eq 500
    answered.error.should eq "KeyError"
    Azu::Dev::Telemetry.traces(store).to_json.should_not contain SECRET
  end

  it "times the requests the app sends, without the query and what looks like a key" do
    server = HTTP::Server.new { |context| context.response.status_code = 418 }
    address = server.bind_tcp("127.0.0.1", 0)
    spawn { server.listen }
    trace = request do |_context|
      HTTP::Client.get("http://#{address}/hooks/T0/a1b2c3d4e5f6a7b8c9d0e1f2?token=#{SECRET}")
      HTTP::Client.get("http://127.0.0.1:1/down") rescue nil
    end
    server.close

    trace.spans.map(&.name).should eq ["GET 127.0.0.1/hooks/T0/[key]", "GET 127.0.0.1/down"]
    trace.spans[0].detail.should eq "answered 418"
    trace.spans[1].error.should eq "Socket::ConnectError"
  end

  it "keeps no header and no body unless asked to, and then no credential" do
    headers = HTTP::Headers{"Content-Type" => "application/json", "Authorization" => "Bearer #{SECRET}", "Accept" => "*/*"}
    sent = %({"name":"Ada","password":"#{SECRET}"})
    answer = ->(context : HTTP::Server::Context) do
      context.request.body.try(&.gets_to_end).should eq sent
      context.response.content_type = "application/json"
      context.response.print %({"id":7,"token":"#{SECRET}"})
    end

    request("/u?api_key=#{SECRET}", "POST", headers, sent, &answer).payload.should be_nil

    Azu.current_config.traces.payloads = true
    trace = request("/u?api_key=#{SECRET}", "POST", headers, sent, &answer)
    payload = trace.payload.not_nil!
    payload.headers["Accept"].should eq "*/*"
    payload.request.not_nil!.should contain "Ada"
    payload.response.not_nil!.should contain %("id":7)

    status, html = page("/traces/#{trace.id}")
    status.should eq 200
    html.should contain "Ada"
    [html, page("/traces/#{trace.id}.json")[1], page("")[1], Azu::Dev::Telemetry.traces(store).to_json].each(&.should_not contain(SECRET))
  end

  it "sends the whole response on, and says why a body is not kept" do
    Azu.current_config.traces.payloads = true
    long = "x" * 40_000
    monitor = Azu::Handler::PerformanceMonitor.new(Azu::PerformanceMetrics.new)
    monitor.next = ->(context : HTTP::Server::Context) do
      context.response.content_type = "application/json"
      context.response.print long
    end
    context, io = create_context
    monitor.call(context)
    context.response.close
    HTTP::Client::Response.from_io(io.rewind).body.should eq long
    store.traces.first.payload.not_nil!.response_omitted.should eq "40000 bytes"

    request { |given| given.response.headers["Content-Encoding"] = "gzip"; given.response.print "z" }
      .payload.not_nil!.response_omitted.should eq "it is compressed"
  end

  it "sends azu dev neither statements nor cache keys nor addresses" do
    request do |_context|
      query("SELECT * FROM users WHERE name = '#{SECRET}'")
      Azu::Instrumentation.cache(SECRET, "get", "memory") { 1 }
    end
    Azu::Dev::Traces.enabled?.should be_true
    json = JSON.parse(Azu::Dev::Telemetry.traces(store).to_json)
    json[0]["spans"].as_a.map(&.["name"]).should eq ["SELECT users", "get"]
    json.to_json.should_not contain SECRET
  end

  it "lists the traces as JSON, and answers one with each statement without its values" do
    sql = "SELECT * FROM users WHERE name = '#{SECRET}' AND id = 7"
    request("/users", headers: HTTP::Headers{"X-Request-ID" => "asked-1"}) { |_context| query(sql); query(sql) }
    trace = request("/notes") { |context| context.response.status_code = 404 }

    status, body = page("/traces.json")
    status.should eq 200
    list = JSON.parse(body)
    list["v"].should eq 1
    list["enabled"].should eq true
    list["traces"].as_a.map { |row| {row["path"], row["status"], row["operations"]} }.should eq [{"/notes", 404, 0}, {"/users", 200, 2}]
    users = list["traces"][1]
    users["request_id"].should eq "asked-1"
    users["totals"][0]["source"].should eq "sql"
    users["totals"][0]["count"].should eq 2
    body.should_not contain SECRET
    body.should_not contain "FROM users"

    span = JSON.parse(page("/traces/#{users["id"]}.json")[1])["spans"][0]
    span["statement"].should eq "SELECT * FROM users WHERE name = ? AND id = ?"
    span["detail"].as_s.should start_with sql
    JSON.parse(page("/traces/#{trace.id}.json")[1])["spans"].as_a.should be_empty

    page("/traces.json", HTTP::Headers{"Host" => "evil.example"})[0].should eq 403
    Azu.current_config.traces.enabled = false
    JSON.parse(page("/traces.json")[1])["enabled"].should eq false
  end

  it "records nothing outside development, or when turned off" do
    Azu.current_config.traces.enabled = false
    before = store.traces.size
    monitor = Azu::Handler::PerformanceMonitor.new(Azu::PerformanceMetrics.new)
    monitor.next = ->(_context : HTTP::Server::Context) { query("SELECT 1") }
    monitor.call(create_context[0])
    Azu.current_config.traces.enabled = true
    with_azu_env(Azu::Environment::Production) { monitor.call(create_context[0]) }
    store.traces.size.should eq before
  end

  it "lists the requests in a tab of their own, each row with the flags it can be narrowed by" do
    request("/missing") { |context| context.response.status_code = 404 }
    request("/fails") { |context| context.response.status_code = 503 }
    threshold = Azu.current_config.database.n_plus_one_threshold
    request("/repeats") { |_context| threshold.times { |i| query("SELECT * FROM users WHERE id = #{i}") } }
    slow = store.open { |id| Trace.new(id, :request, "GET", "/slow") }
    slow.status = 200
    store.close(slow, Azu::Dev::TraceStore::SLOW_MS)
    job = store.open { |id| Trace.new(id, :job, "JOB", "mail", "WelcomeJob") }
    store.close(job, 1.0)

    html = page("")[1]
    rows = html.scan(/<tr class='azd-trace-row' data-filter='([^']*)' data-flags='([^']*)'/).to_h { |row| {row[1], row[2]} }
    flags = ->(name : String) { rows.find!(&.[0].includes?(name))[1] }
    flags.call("/missing").should eq "4xx"
    flags.call("/fails").should eq "5xx"
    flags.call("/repeats").should eq "2xx n1"
    flags.call("/slow").should eq "2xx slow"
    flags.call("WelcomeJob").should eq "job"

    panel = html[html.index!("id='panel-requests'")...html.index!("id='panel-logs'")]
    counts = panel.scan(/data-flag='([^']*)'[^>]*>[^<]*<span class='azd-count'>(\d+)</).to_h { |chip| {chip[1], chip[2].to_i} }
    counts.should eq({"" => 5, "5xx" => 1, "4xx" => 1, "slow" => 1, "n1" => 1, "job" => 1})
    html[html.index!("id='panel-tracing'")...html.index!("id='panel-database'")].should_not contain "azd-trace-row"

    Azu.current_config.traces.enabled = false
    page("")[1].should contain "Traces are off"
  end

  it "links a request to its trace wherever it is listed, while the trace is kept" do
    metrics = Azu::PerformanceMetrics.new
    monitor = Azu::Handler::PerformanceMonitor.new(metrics)
    monitor.next = ->(context : HTTP::Server::Context) { context.response.print "ok" }
    headers = HTTP::Headers{"X-Request-ID" => "linked-request"}
    monitor.call(create_context("GET", "/linked", headers)[0])
    url = "/dev-dashboard/traces/#{store.traces.first.id}"
    render = -> { Azu::Components::DevDashboardComponent.new(metrics).render }
    panel = ->(html : String, id : String, after : String) { html[html.index!("id='panel-#{id}'")...html.index!("id='panel-#{after}'")] }

    html = render.call
    panel.call(html, "logs", "errors").should contain "<a href='#{url}' class='azd-link' data-action='trace'>Open the trace</a>"
    panel.call(html, "tracing", "database").should contain "<a href='#{url}' class='azd-link' data-action='trace'>/linked</a>"

    store.clear
    html = render.call
    html.should_not contain url
    panel.call(html, "tracing", "database").should contain "/linked"
  end

  it "takes the newest trace of an id that a client sent twice" do
    headers = HTTP::Headers{"X-Request-ID" => "twice"}
    request("/first", headers: headers) { |_context| nil }
    second = request("/second", headers: headers) { |_context| nil }
    store.by_request["twice"].should eq second.id
  end

  it "escapes what a client sent, and answers only its own host" do
    trace = request("/<script>alert(1)</script>") { |_context| query("SELECT '<img src=x>' FROM users") }
    html = page("/traces/#{trace.id}")[1]
    html.should_not contain "<script>alert(1)"
    html.should_not contain "<img src=x>"
    page("")[1].should contain "/dev-dashboard/traces/#{trace.id}"
    page("/traces/#{trace.id}", HTTP::Headers{"Host" => "evil.example"})[0].should eq 403
    page("/traces/nope")[0].should eq 404
    page("/traces/nope.json")[0].should eq 404
  end
end

describe Azu::Dev::TraceStore do
  it "keeps a failed trace longer than the newest ones, and only so many operations" do
    kept = Azu::Dev::TraceStore.new(capacity: 2, notable_capacity: 1)
    names = ["/fails", "/a", "/b", "/c"]
    names.each do |path|
      trace = kept.open { |id| Azu::Dev::Trace.new(id, :request, "GET", path) }
      trace.status = path == "/fails" ? 500 : 200
      (Azu::Dev::Trace::MAX_SPANS + 3).times { kept.push(trace, Azu::Dev::Trace::Span.new(:sql, "q", 0.0, 1.0)) } if path == "/c"
      kept.close(trace, 1.0)
    end
    kept.traces.map(&.path).should eq ["/c", "/b", "/fails"]
    kept.traces.first.spans.size.should eq Azu::Dev::Trace::MAX_SPANS
    kept.traces.first.dropped.should eq 3
  end
end
