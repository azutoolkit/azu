require "../../spec_helper"
require "../../../src/azu/mcp/mcp"
require "../../../src/azu/mcp/tasks"
require "../../../src/azu/testing/testing"

# Tasks run as azu runs: a namespace and a Redis pool of their own, as in spec/azu/runs/runs_spec.cr.
private NAMESPACE = "azuspec-tasks#{Random.rand(1_000_000)}"
private TRANSPORT = JoobQ::RedisStore.new(pool_size: 20)

module MCPTasksSpec
  struct Report
    include Azu::Response
    include JSON::Serializable

    getter title : String
    getter by : String

    def initialize(@title : String, @by : String)
    end

    def render
      to_json
    end
  end

  struct ReportRequest
    include Azu::Request

    getter title : String

    validate title, presence: true

    def initialize(@title = "")
    end
  end

  # A slow report: may run as a task.
  struct ReportEndpoint
    include Azu::Endpoint(ReportRequest, Report)

    require_permissions :reports_write
    mcp_tool "build_report", task: true

    def call : Report
      content_type "application/json"
      raise Azu::Response::BadRequest.new("no such report") if report_request.title == "broken"
      sleep 300.milliseconds if report_request.title == "slow"
      Report.new(report_request.title, principal!.id)
    end
  end

  # Waits for a person before it runs.
  struct PublishEndpoint
    include Azu::Endpoint(ReportRequest, Report)

    mcp_tool "publish_report", task: :required, confirm: true

    def call : Report
      content_type "application/json"
      Report.new(report_request.title, principal!.id)
    end
  end

  # Not a task.
  struct PingEndpoint
    include Azu::Endpoint(Azu::BareRequest, Report)

    mcp_tool "ping_reports"

    def call : Report
      content_type "application/json"
      Report.new("pong", principal?.try(&.id) || "nobody")
    end
  end

  WRITER = Azu::Auth::Identity.new("writer-1", roles: ["staff"], permissions: ["reports_write"])
  READER = Azu::Auth::Identity.new("reader-1")
  AGENT  = Azu::Auth::Agent.new("agent-1", permissions: ["reports_write"], delegator: Azu::Auth::Identity.new("ada"))
  PERSON = Azu::Auth::Identity.new("ada")

  def self.app : Azu::App
    app = Azu::App.new
    app.config.auth.enabled = true
    app.config.auth.authenticator = Azu::Auth::BearerAuthenticator.new({"writer" => WRITER, "reader" => READER, "agent" => AGENT})
    app.routes do
      post "/reports", ReportEndpoint, public: false
      post "/reports/publish", PublishEndpoint, public: false
      get "/reports/ping", PingEndpoint, public: true
    end
    app
  end

  def self.client : Azu::Testing::Client
    app = self.app
    handlers = [
      Azu::Handler::Rescuer.new,
      Azu::Handler::Authentication.new(app.config),
      Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("reports", "1.0.0"),
        task_settings: Azu::MCP::TaskSettings.new(poll_interval: 500.milliseconds, wait: 10.seconds)),
    ] of HTTP::Handler
    Azu::Testing::Client.new(app, handlers)
  end

  def self.rpc(client : Azu::Testing::Client, method : String, params = nil, token : String? = "writer") : JSON::Any
    message = {"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params}
    headers = HTTP::Headers{"Content-Type" => "application/json"}
    headers["Authorization"] = "Bearer #{token}" if token
    client.post("/mcp", headers: headers, body: message.to_json).json
  end

  def self.call(client, tool : String, arguments, token = "writer", task = true) : JSON::Any
    params = {"name" => JSON::Any.new(tool), "arguments" => JSON.parse(arguments.to_json)}
    params["task"] = JSON.parse(%({"ttl":60000})) if task
    rpc(client, "tools/call", params, token)
  end

  def self.get(client, id : String, token = "writer") : JSON::Any
    rpc(client, "tasks/get", {"taskId" => id}, token)
  end

  # Polls tasks/get until the task is in `status`.
  def self.until_status(client, id : String, status : String, token = "writer") : JSON::Any
    deadline = Time.instant + 10.seconds
    loop do
      task = get(client, id, token)["result"]
      return task if task["status"] == status
      raise "task #{id} is #{task["status"]}, not #{status}" if Time.instant > deadline
      sleep 50.milliseconds
    end
  end

  # Polls until the run waits at its confirm step.
  def self.until_waiting(client, id : String, token = "agent") : Nil
    deadline = Time.instant + 10.seconds
    until get(client, id, token)["result"]["statusMessage"]? == "waiting for a person's approval"
      raise "task #{id} never waited" if Time.instant > deadline
      sleep 50.milliseconds
    end
  end
end

private def with_worker(&)
  worker = Azu::Runs.worker(activity_workers: 2, orchestrators: 1, scheduler: false, transport: TRANSPORT)
  worker.start
  begin
    yield
  ensure
    worker.stop
  end
end

describe Azu::MCP::Tasks do
  before_each do
    Azu::Runs.store = JoobQPro::Workflows::Store.new(TRANSPORT.redis, namespace: NAMESPACE)
    Azu::Runs.config.principal = nil
    Azu::MCP::Tasks.approve_by = nil
  end

  it "declares tasks and each tool's task support" do
    client = MCPTasksSpec.client
    result = MCPTasksSpec.rpc(client, "initialize", {"protocolVersion" => "2025-11-25"})["result"]
    result["capabilities"]["tasks"]["requests"]["tools"]["call"].as_h.should be_empty
    result["capabilities"]["tasks"]["list"]?.should_not be_nil
    result["capabilities"]["tasks"]["cancel"]?.should_not be_nil

    tools = MCPTasksSpec.rpc(client, "tools/list")["result"]["tools"].as_a.to_h { |tool| {tool["name"].as_s, tool} }
    tools["build_report"]["execution"]["taskSupport"].should eq "optional"
    tools["publish_report"]["execution"]["taskSupport"].should eq "required"
    tools["ping_reports"]["execution"]?.should be_nil
  end

  it "answers a task at once and its result when it is done, as the caller" do
    client = MCPTasksSpec.client
    created = MCPTasksSpec.call(client, "build_report", {title: "Q3"})["result"]["task"]
    created["status"].should eq "working"
    created["ttl"].raw.should be_nil
    created["pollInterval"].should eq 500
    Time.parse_rfc3339(created["createdAt"].as_s).should be_close(Time.utc, 1.minute)
    id = created["taskId"].as_s

    with_worker do
      task = MCPTasksSpec.until_status(client, id, "completed")
      task["lastUpdatedAt"].as_s.should_not be_empty
      result = MCPTasksSpec.rpc(client, "tasks/result", {"taskId" => id})["result"]
      result["isError"].should be_false
      result["structuredContent"].should eq JSON.parse(%({"title":"Q3","by":"writer-1"}))
      result["_meta"]["io.modelcontextprotocol/related-task"]["taskId"].should eq id
    end
  end

  it "keeps no credential in the run, and the route still checks the caller" do
    client = MCPTasksSpec.client
    allowed = MCPTasksSpec.call(client, "build_report", {title: "Q4"})["result"]["task"]["taskId"].as_s
    refused = MCPTasksSpec.call(client, "build_report", {title: "Q4"}, token: "reader")["result"]["task"]["taskId"].as_s

    with_worker do
      MCPTasksSpec.until_status(client, allowed, "completed")
      failed = MCPTasksSpec.until_status(client, refused, "failed", token: "reader")
      failed["statusMessage"].as_s.should contain "Insufficient permissions"
      result = MCPTasksSpec.rpc(client, "tasks/result", {"taskId" => refused}, "reader")["result"]
      result["isError"].should be_true
    end

    stored = Azu::Runs.state(allowed).not_nil!.input.to_json
    stored.should contain %("writer-1")
    stored.should contain "reports_write"
    stored.should_not contain "Bearer"
    stored.should_not contain %("writer")
  end

  it "reports a tool's error as a failed task with the tool's result" do
    client = MCPTasksSpec.client
    id = MCPTasksSpec.call(client, "build_report", {title: "broken"})["result"]["task"]["taskId"].as_s
    with_worker do
      MCPTasksSpec.until_status(client, id, "failed")["statusMessage"].as_s.should contain "no such report"
      MCPTasksSpec.rpc(client, "tasks/result", {"taskId" => id})["result"]["content"][0]["text"].as_s.should contain "no such report"
    end
  end

  it "stops when config.principal no longer gives the caller" do
    Azu::Runs.config.principal = ->(actor : Azu::Runs::Actor, snapshot : Azu::Runs::Snapshot) {
      actor.id == "agent-1" ? nil : snapshot.principal.as(Azu::Auth::Principal?)
    }
    client = MCPTasksSpec.client
    id = MCPTasksSpec.call(client, "build_report", {title: "Q1"}, token: "agent")["result"]["task"]["taskId"].as_s
    with_worker do
      MCPTasksSpec.until_status(client, id, "failed", token: "agent")["statusMessage"].as_s.should contain "may no longer act"
    end
  end

  it "shows a task to its caller only" do
    client = MCPTasksSpec.client
    id = MCPTasksSpec.call(client, "build_report", {title: "mine"})["result"]["task"]["taskId"].as_s

    %w[tasks/get tasks/result tasks/cancel].each do |method|
      error = MCPTasksSpec.rpc(client, method, {"taskId" => id}, "reader")["error"]
      error["code"].should eq -32602
      error["message"].should eq "No task #{id}"
    end
    MCPTasksSpec.rpc(client, "tasks/get", {"taskId" => "nope"})["error"]["code"].should eq -32602

    mine = MCPTasksSpec.rpc(client, "tasks/list")["result"]["tasks"].as_a.map(&.["taskId"])
    mine.should contain id
    theirs = MCPTasksSpec.rpc(client, "tasks/list", nil, "reader")["result"]["tasks"].as_a.map(&.["taskId"])
    theirs.should_not contain id
  end

  it "pages tasks/list with an opaque cursor" do
    client = MCPTasksSpec.client
    MCPTasksSpec.rpc(client, "tasks/list", {"cursor" => "not a cursor"})["error"]["code"].should eq -32602
  end

  it "waits for a person before a confirm: tool runs, and an agent cannot decide" do
    client = MCPTasksSpec.client
    approved = MCPTasksSpec.call(client, "publish_report", {title: "go"}, token: "agent")["result"]["task"]["taskId"].as_s
    declined = MCPTasksSpec.call(client, "publish_report", {title: "no"}, token: "agent")["result"]["task"]["taskId"].as_s

    with_worker do
      MCPTasksSpec.until_waiting(client, approved)
      expect_raises(Azu::Runs::Refused, /an agent cannot decide/) do
        Azu::Runs.approve(approved, "confirm", principal: MCPTasksSpec::AGENT)
      end
      Azu::Runs.approve(approved, "confirm", principal: MCPTasksSpec::PERSON)
      MCPTasksSpec.until_status(client, approved, "completed", token: "agent")
      result = MCPTasksSpec.rpc(client, "tasks/result", {"taskId" => approved}, "agent")["result"]
      result["structuredContent"]["by"].should eq "agent-1"

      MCPTasksSpec.until_waiting(client, declined)
      Azu::Runs.approve(declined, "confirm", principal: MCPTasksSpec::PERSON, approve: false, note: "not today")
      MCPTasksSpec.until_status(client, declined, "failed", token: "agent")["statusMessage"].as_s.should contain "not today"
    end
  end

  it "refuses an approver the handler's approve_by does not accept" do
    Azu::MCP::Tasks.approve_by = Azu::Access.role("publisher")
    client = MCPTasksSpec.client
    id = MCPTasksSpec.call(client, "publish_report", {title: "go"}, token: "agent")["result"]["task"]["taskId"].as_s
    with_worker do
      MCPTasksSpec.until_waiting(client, id)
      expect_raises(Azu::Runs::Refused, /may not decide/) do
        Azu::Runs.approve(id, "confirm", principal: MCPTasksSpec::PERSON)
      end
    end
  end

  it "cancels a task that has not finished, and only once" do
    client = MCPTasksSpec.client
    id = MCPTasksSpec.call(client, "publish_report", {title: "later"}, token: "agent")["result"]["task"]["taskId"].as_s
    cancelled = MCPTasksSpec.rpc(client, "tasks/cancel", {"taskId" => id}, "agent")["result"]
    cancelled["status"].should eq "cancelled"
    MCPTasksSpec.get(client, id, "agent")["result"]["status"].should eq "cancelled"
    MCPTasksSpec.rpc(client, "tasks/cancel", {"taskId" => id}, "agent")["error"]["code"].should eq -32602
    MCPTasksSpec.rpc(client, "tasks/result", {"taskId" => id}, "agent")["result"]["isError"].should be_true
  end

  it "answers -32601 for a task on a tool without task support, and a required one called directly" do
    client = MCPTasksSpec.client
    MCPTasksSpec.call(client, "ping_reports", {} of String => String)["error"]["code"].should eq -32601
    MCPTasksSpec.call(client, "publish_report", {title: "x"}, task: false)["error"]["code"].should eq -32601
    MCPTasksSpec.call(client, "ping_reports", {} of String => String, task: false)["result"]["isError"].should be_false
    MCPTasksSpec.call(client, "build_report", {title: "now"}, task: false)["result"]["structuredContent"]["by"].should eq "writer-1"
  end

  it "needs a signed-in caller to start or read a task" do
    app = MCPTasksSpec.app
    server = Azu::MCP::Server.new(app, Azu::MCP::Info.new("reports", "1.0.0"), Azu::MCP::Catalog.new(app))
    anonymous = HTTP::Server::Context.new(HTTP::Request.new("POST", "/mcp"), HTTP::Server::Response.new(IO::Memory.new))
    call = JSON.parse(%({"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"build_report","arguments":{"title":"x"},"task":{}}}))
    server.handle(call, anonymous).not_nil!["error"].as(Azu::OpenAPI::Map)["code"].should eq -32600
    get = JSON.parse(%({"jsonrpc":"2.0","id":2,"method":"tasks/get","params":{"taskId":"abc"}}))
    server.handle(get, anonymous).not_nil!["error"].as(Azu::OpenAPI::Map)["code"].should eq -32602
  end

  it "answers -32603 from tasks/result while a task is still working past the wait" do
    client = MCPTasksSpec.client
    handlers = [
      Azu::Handler::Rescuer.new,
      Azu::Handler::Authentication.new(client.app.config),
      Azu::MCP::Handler.new(client.app, info: Azu::MCP::Info.new("reports", "1.0.0"),
        task_settings: Azu::MCP::TaskSettings.new(wait: 100.milliseconds)),
    ] of HTTP::Handler
    impatient = Azu::Testing::Client.new(client.app, handlers)
    id = MCPTasksSpec.call(impatient, "publish_report", {title: "wait"}, token: "agent")["result"]["task"]["taskId"].as_s
    error = MCPTasksSpec.rpc(impatient, "tasks/result", {"taskId" => id}, "agent")["error"]
    error["code"].should eq -32603
    error["message"].as_s.should contain "still working"
  end
end

describe Azu::Runs::Snapshot do
  it "rebuilds an agent with its delegator and a person with MFA, never with claims" do
    agent = Azu::Runs::Snapshot.of(MCPTasksSpec::AGENT).principal.as(Azu::Auth::Agent)
    agent.agent?.should be_true
    agent.delegator.try(&.id).should eq "ada"
    agent.has_permission?(:reports_write).should be_true

    person = Azu::Auth::Identity.new("bo", roles: ["admin"], amr: ["pwd", "otp"], claims: {"secret" => JSON::Any.new("x")})
    rebuilt = Azu::Runs::Snapshot.of(person).principal
    rebuilt.has_role?(:admin).should be_true
    rebuilt.mfa_verified?.should be_true
    rebuilt.claims.should be_empty
    Azu::Runs::Snapshot.of(person).to_json.should_not contain "secret"
  end
end
