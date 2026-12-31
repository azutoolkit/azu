require "../../spec_helper"
require "sqlite3"
require "../../../src/azu/cql"
require "../../../src/azu/dev/dev"
require "../../../src/azu/llm"
require "../../support/integration_helpers"

include IntegrationHelpers

private alias BoxReport = Azu::Dev::BoxReport
private alias Level = Azu::Dev::BoxReport::Level
private alias Trace = Azu::Dev::Trace

BoxSpecDB = Azu::CQL.schema(:box_spec, "sqlite3://%3Amemory%3A") do
  table :box_authors do
    primary :id, Int64
    column :name, String
  end
  table :box_posts do
    primary :id, Int64
    column :author_id, Int64
    column :editor_id, Int64
    foreign_key :author_id, references: :box_authors
    foreign_key :editor_id, references: :box_authors
    index :editor_id
  end
end
BOX_SPEC_ADAPTER = Azu::CQL::SchemaAdapter.new(BoxSpecDB)

# Declaring a schema gives it to the dashboard, where the specs of the other files expect no database.
Azu::QueryStore.instance.adapter = nil

module BoxSpecShop
  struct Shown
    include Azu::Response

    def render
      "shown"
    end
  end

  struct Posts::ShowEndpoint
    include Azu::Endpoint(Azu::Request, Shown)

    def call : Shown # the line the report names
      Shown.new
    end
  end

  struct Posts::CreateEndpoint
    include Azu::Endpoint(Azu::Request, Shown)

    def call : Shown
      Shown.new
    end
  end

  # Named like the posts' one: only the path tells their requests apart.
  struct Users::ShowEndpoint
    include Azu::Endpoint(Azu::Request, Shown)

    def call : Shown
      Shown.new
    end
  end

  class FeedChannel < Azu::Channel
    def on_connect
    end

    def on_message(message : String)
    end

    def on_binary(binary : Bytes)
    end

    def on_ping(message : String)
    end

    def on_pong(message : String)
    end

    def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
    end
  end
end

private def config(auth : Bool = false) : Azu::Configuration
  Azu::Configuration.new.tap do |config|
    config.env = Azu::Environment::Development
    config.auth.enabled = auth
    config.router.get "/posts/:id", BoxSpecShop::Posts::ShowEndpoint
    config.router.post "/posts", BoxSpecShop::Posts::CreateEndpoint
    config.router.get "/users/:id", BoxSpecShop::Users::ShowEndpoint, public: true
    config.router.ws "/feed", BoxSpecShop::FeedChannel
  end
end

# Stores of an example's own, and the few things it records in them.
private class Kept
  getter stores = BoxReport::Stores.new(Azu::PerformanceMetrics.new, Azu::Dev::Seen.new, Azu::Dev::TraceStore.new, Azu::QueryStore.instance,
    Azu::ErrorStore.new, Azu::JobStore.new, Azu::Dev::MailStore.new, Azu::Dev::LLMStore.new, Azu::Dev::StorageStore.new)

  def request(path : String, ms : Float64 = 5.0, status : Int32 = 200, method : String = "GET", endpoint : String = "ShowEndpoint") : Nil
    stores.metrics.record_request(endpoint, method, path, ms, 0_i64, 0_i64, status)
  end

  def query(sql : String, ms : Float64 = 1.0, request : String? = "r1", error : String? = nil) : Nil
    stores.queries.record_query(sql, ["'secret'"], ms, 1_i64, error, "src/posts.cr:7 in 'all'", nil, request, "ShowEndpoint", "GET", "/posts/7", 0_u64)
  end

  def trace(kind : Trace::Kind, path : String, handler : String, ms : Float64 = 5.0, touched : Array(Azu::Dev::Seen::Node) = [] of Azu::Dev::Seen::Node, spans : Array(Trace::Span) = [] of Trace::Span) : Nil
    trace = stores.traces.open { |id| Trace.new(id, kind, kind.job? ? "JOB" : "GET", path, handler, "r1") }
    spans.each { |span| stores.traces.push(trace, span) }
    touched.each { |node| stores.traces.touch(trace, node) }
    stores.traces.close(trace, ms)
  end

  def seen(handler : String, *nodes : Azu::Dev::Seen::Node) : Nil
    stores.seen.record({"endpoints", "BoxSpecShop::#{handler}"}, nodes.to_a)
  end

  def report(box : String, config : Azu::Configuration = config()) : BoxReport
    BoxReport.find(box, stores, config).should_not be_nil
    BoxReport.find(box, stores, config) || raise "no box #{box}"
  end
end

private def texts(report : BoxReport, level : Level) : Array(String)
  report.findings.select(&.level.==(level)).map(&.text)
end

private def with_database(&) : Nil
  Azu::QueryStore.instance.clear
  Azu::QueryStore.instance.adapter = BOX_SPEC_ADAPTER
  yield Kept.new
ensure
  Azu::QueryStore.instance.adapter = nil
  Azu::QueryStore.instance.clear
end

describe BoxReport do
  it "knows no other box than those of the map" do
    kept = Kept.new
    {"services/Nothing", "posts", "", "/", "nonsense/Posts"}.each { |box| BoxReport.find(box, kept.stores, config).should be_nil }
  end

  it "says what is in a service that was never called" do
    report = Kept.new.report("services/Posts")

    report.routes.map(&.endpoint.id).should eq ["POST /posts", "GET /posts/:id"]
    line = File.read_lines(__FILE__).index!(&.includes?("# the line the report names")) + 1
    report.routes.last.source.to_s.should match(/spec\/azu\/dev\/box_report_spec\.cr:#{line}$/)
    report.routes.first.uses.should be_nil
    report.numbers.try(&.calls).should eq 0
    report.numbers.try(&.p95).should be_nil
    {report.findings, report.used_by, report.uses, report.traces}.all?(&.empty?).should be_true
  end

  it "names the line of a channel" do
    report = Kept.new.report("services/BoxSpecShop")
    report.routes.map(&.endpoint.method).should eq ["WS"]
    report.routes.first.source.to_s.should contain "box_report_spec.cr:"
    report.routes.first.numbers.should be_nil
  end

  it "counts the requests of each endpoint, told apart by their path and method" do
    kept = Kept.new
    19.times { |i| kept.request("/posts/#{i}?page=2", 10.0) }
    kept.request("/posts/20", 900.0, 500)
    kept.request("/posts", 3.0, 422, "POST", "CreateEndpoint")
    kept.request("/users/1", 5000.0, 500)
    report = kept.report("services/Posts")

    create, show = report.routes.map(&.numbers).compact
    {show.calls, show.failed, show.p50, show.p95, show.p99, show.slowest}.should eq({20, 1, 10.0, 10.0, 900.0, 900.0})
    {create.calls, create.failed, create.refused, create.p95, create.slowest}.should eq({1, 0, 1, nil, 3.0})
    report.numbers.try(&.calls).should eq 21
    texts(report, :bad).should eq ["1 of 20 requests to GET /posts/:id failed with a 5xx"]
    texts(report, :warn).should be_empty # one slow request of twenty does not make it slow
  end

  it "matches a path with the pattern of its route" do
    {
      {"/posts/:id", "/posts/7?a=/b", true}, {"/posts/:id", "/posts", false}, {"/posts/:id", "/posts/7/edit", false},
      {"/files/*path", "/files/a/b", true}, {"/", "/", true}, {"/", "/posts", false},
    }.each { |pattern, path, matches| BoxReport.matches?(pattern, path).should eq matches }
  end

  it "points at endpoints without an access rule only where the app has authentication" do
    kept = Kept.new
    kept.report("services/Posts").findings.should be_empty
    report = kept.report("services/Posts", config(auth: true))
    texts(report, :warn).should eq ["POST /posts declares no access rule"]
    texts(report, :info).should eq ["GET /posts/:id declares no access rule"]
    kept.report("services/Users", config(auth: true)).findings.should be_empty
  end

  it "says what a change reaches, also through others and round a circle" do
    kept = Kept.new
    kept.seen("Posts::ShowEndpoint", {"jobs", "MailJob"})
    kept.stores.seen.record({"jobs", "MailJob"}, [{"tables", "letters"}, {"jobs", "RetryJob"}])
    kept.stores.seen.record({"jobs", "RetryJob"}, [{"jobs", "MailJob"}])
    report = kept.report("tables/letters")

    report.declared?.should be_false
    report.used_by.map(&.name).should eq ["jobs/MailJob"]
    report.reaches.map { |link| {link.name, link.through} }.to_set.should eq Set{ {"services/Posts", "jobs/MailJob"}, {"jobs/RetryJob", "jobs/MailJob"} }
    kept.report("jobs/MailJob").uses.map(&.name).should eq ["jobs/RetryJob", "tables/letters"]
    kept.report("jobs/MailJob").reaches.should be_empty
  end

  it "reads a table's keys, statements and what sends them" do
    with_database do |kept|
      3.times { |i| kept.query("SELECT * FROM box_posts WHERE id = #{i}", 10.0) }
      kept.query("INSERT INTO box_posts (author_id) VALUES ('secret')", 400.0)
      kept.query("SELECT * FROM box_authors")
      report = kept.report("tables/box_posts")

      report.table.try(&.columns.map(&.name)).should eq ["id", "author_id", "editor_id"]
      report.numbers.try(&.calls).should eq 4
      report.facts["reads and writes"].should eq "3 read, 1 write"
      report.operations.map { |one| {one.count, one.writes, one.callers} }.should eq [{1, true, ["src/posts.cr:7 in 'all'"]}, {3, false, ["src/posts.cr:7 in 'all'"]}]
      warnings = texts(report, :warn)
      warnings.count(&.starts_with?("No declared index starts with author_id")).should eq 1
      warnings.none?(&.includes?("editor_id")).should be_true
      warnings.count(&.starts_with?("N+1")).should eq 1
      warnings.count(&.includes?("took longer than")).should eq 1
      [report.to_json, report.to_markdown].each(&.should_not contain("secret"))

      kept.report("tables/box_authors").referrers.map { |key| {key.table, key.columns} }.should eq [{"box_posts", ["author_id"]}, {"box_posts", ["editor_id"]}]
    end
  end

  it "says when a table that is used is not declared" do
    with_database do |kept|
      kept.stores.seen.record({"jobs", "OldJob"}, [{"tables", "legacy"}])
      texts(kept.report("tables/legacy"), :warn).should eq ["The app uses this table, and its schema does not declare it"]
    end
  end

  it "counts the jobs of a class and why they failed, apart from the steps of runs" do
    kept = Kept.new
    kept.stores.seen.record({"jobs", "MailJob"}, [{"mailers", "News"}])
    kept.stores.jobs.record("1", "mail", "completed", "MailJob", duration_ms: 20.0)
    kept.stores.jobs.record("2", "mail", "failed", "MailJob", duration_ms: 700.0, error: "refused")
    kept.stores.jobs.record("3", "mail", "enqueued", "MailJob")
    kept.stores.jobs.record("4", "runs", "failed", "MailJob/send", error: "other")
    report = kept.report("jobs/MailJob")

    {report.numbers.try(&.calls), report.numbers.try(&.failed), report.numbers.try(&.slowest)}.should eq({3, 1, 700.0})
    texts(report, :bad).should eq ["MailJob failed 1 time: refused"]
    texts(report, :info).first.should contain "another process"
  end

  it "counts the mails, the calls of a model, a host and a cache" do
    kept = Kept.new
    event = Azu::Instrumentation::MailEvent.new("News#weekly", "smtp", 1, false, "Refused", 5.milliseconds)
    kept.stores.mail.record(event)
    call = Azu::Instrumentation::LLMEvent.new("claude", "abc", 10_i64, 4_i64, 900.milliseconds, "ok", nil, nil, nil, nil)
    2.times { kept.stores.llm.record(call) }
    kept.stores.metrics.record_cache("k", "get", "memory", 0.1, hit: true)
    kept.stores.metrics.record_cache("k", "get", "memory", 0.1, hit: false)
    kept.stores.seen.record({"jobs", "J"}, [{"mailers", "News#weekly"}, {"models", "claude"}, {"stores", "memory cache"}, {"hosts", "api.test"}])
    spans = [Trace::Span.new(:http, "POST api.test/charge", 0.0, 30.0, "answered 503"), Trace::Span.new(:http, "GET other.test/", 0.0, 1.0)]
    kept.trace(:request, "/users/1", "BoxSpecShop::Users::ShowEndpoint", touched: [{"hosts", "api.test"}], spans: spans)

    texts(kept.report("mailers/News#weekly"), :bad).should eq ["1 of 1 mails failed: Refused"]
    model = kept.report("models/claude")
    {model.facts["tokens in"], model.facts["tokens out"], model.facts["different prompts"]}.should eq({"20", "8", "1"})
    texts(model, :warn).should eq ["It took 900 ms at its slowest"]
    kept.report("stores/memory cache").facts["hit rate"].should eq "50.0% of 2 reads"
    host = kept.report("hosts/api.test")
    host.operations.map { |one| {one.text, one.failed} }.should eq [{"POST api.test/charge", 1}]
    host.findings.map { |finding| {finding.level, finding.link} }.should eq [{Level::Bad, "traces/#{host.traces.first.id}"}]
  end

  it "keeps the newest traces, and the slowest of the others" do
    kept = Kept.new
    12.times { |i| kept.trace(:request, "/posts/#{i}", "BoxSpecShop::Posts::ShowEndpoint", ms: i == 0 ? 900.0 : 1.0) }
    kept.trace(:request, "/users/1", "BoxSpecShop::Users::ShowEndpoint")
    report = kept.report("services/Posts")
    report.traces.size.should eq BoxReport::NEWEST + BoxReport::SLOWEST
    report.traces.map(&.path)[0, 2].should eq ["/posts/11", "/posts/10"]
    report.traces[BoxReport::NEWEST].path.should eq "/posts/0"
  end

  it "answers a page and JSON, escaped, and to this machine only" do
    metrics = Azu::PerformanceMetrics.new
    get = ->(address : String, host : String) do
      context, io = create_context("GET", "/dev-dashboard/catalog/box#{address}", HTTP::Headers{"Host" => host})
      Azu::Handler::DevDashboard.new(metrics: metrics).call(context)
      context.response.close
      response = HTTP::Client::Response.from_io(io.rewind)
      {response.status_code, response.body}
    end
    Azu::Dev::Seen.instance.clear
    Azu::Dev::Seen.instance.record({"jobs", "J"}, [{"hosts", "<script>alert(1)</script>"}])
    Azu.with_config(config) do
      status, page = get.call("?name=services/Posts", "localhost:4000")
      status.should eq 200
      page.should contain "class='azd-main azd-box-page'"
      page.should contain "data-fold='GET /posts/:id'"
      status, body = get.call(".json?name=services/Posts", "localhost:4000")
      status.should eq 200
      JSON.parse(body)["routes"][0]["endpoint"]["handler"].should eq "BoxSpecShop::Posts::CreateEndpoint"

      status, page = get.call("?name=#{URI.encode_www_form("hosts/<script>alert(1)</script>")}", "localhost:4000")
      status.should eq 200
      page.should_not contain "<script>alert(1)"
      status, page = get.call("?name=%3Cscript%3Ealert(1)", "localhost:4000")
      status.should eq 404
      page.should_not contain "<script>alert(1)"
      get.call(".json", "localhost:4000")[0].should eq 404
      {"?name=services/Posts", ".json?name=services/Posts"}.each do |address|
        status, body = get.call(address, "evil.example.com")
        status.should eq 403
        body.should_not contain "BoxSpecShop"
      end
    end
  ensure
    Azu::Dev::Seen.instance.clear
  end
end
