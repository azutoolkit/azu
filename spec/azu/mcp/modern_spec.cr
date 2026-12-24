require "../../spec_helper"
require "../../../src/azu/mcp/mcp"
require "../../../src/azu/testing/testing"

# Protocol 2026-07-28: every request names its version, its client and what it can do; there is no handshake.
module MCPModernSpec
  VERSION = "2026-07-28"
  META    = {
    "io.modelcontextprotocol/protocolVersion"    => JSON::Any.new(VERSION),
    "io.modelcontextprotocol/clientInfo"         => JSON.parse(%({"name": "ExampleClient", "version": "1.0.0"})),
    "io.modelcontextprotocol/clientCapabilities" => JSON.parse("{}"),
  }

  struct Weather
    include Azu::Response
    include JSON::Serializable

    getter location : String
    getter asked_by : String?

    def initialize(@location : String, @asked_by : String? = nil)
    end

    def render
      to_json
    end
  end

  struct WeatherRequest
    include Azu::Request

    getter location : String = ""

    validate location, presence: true

    def initialize(@location = "")
    end
  end

  struct WeatherEndpoint
    include Azu::Endpoint(WeatherRequest, Weather)

    mcp_tool "get_weather"

    def call : Weather
      content_type "application/json"
      Weather.new(weather_request.location, principal.try(&.id))
    end
  end

  struct AlertEndpoint
    include Azu::Endpoint(WeatherRequest, Weather)

    require_permissions :alerts_write
    mcp_tool "alert"

    def call : Weather
      content_type "application/json"
      Weather.new(weather_request.location)
    end
  end

  # Asks the handler's `approval` first.
  struct ResetEndpoint
    include Azu::Endpoint(WeatherRequest, Weather)

    mcp_tool "reset", confirm: true

    def call : Weather
      content_type "application/json"
      Weather.new(weather_request.location)
    end
  end

  # Asks for approval, and may run as a task.
  struct PurgeEndpoint
    include Azu::Endpoint(WeatherRequest, Weather)

    mcp_tool "purge", confirm: true, task: true

    def call : Weather
      content_type "application/json"
      Weather.new(weather_request.location)
    end
  end

  # Declared to run as a task.
  struct ForecastEndpoint
    include Azu::Endpoint(WeatherRequest, Weather)

    mcp_tool "build_forecast", task: :required

    def call : Weather
      content_type "application/json"
      Weather.new(weather_request.location)
    end
  end

  # A task backend written for the earlier protocol only.
  class NoTasks < Azu::MCP::TaskBackend
    def attach(app : Azu::App) : Nil
    end

    def start(tool : Azu::MCP::Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context, settings : Azu::MCP::TaskSettings) : Azu::OpenAPI::Map
      raise "not called"
    end

    def handle(method : String, params : Hash(String, JSON::Any), context : HTTP::Server::Context, settings : Azu::MCP::TaskSettings) : Azu::OpenAPI::Map
      raise "not called"
    end
  end

  # Stands in for `azu/mcp/tasks`, which needs Redis: enough to say that the server runs tasks.
  class ExtensionTasks < NoTasks
    def extension? : Bool
      true
    end

    def start_extension(tool : Azu::MCP::Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context, settings : Azu::MCP::TaskSettings) : Azu::OpenAPI::Map
      Azu::OpenAPI::Map{"resultType" => "task", "taskId" => "task-1"}
    end
  end

  # A store that is down.
  class DownStore < Azu::Cache::MemoryStore
    def increment(key : String, amount : Int32 = 1, ttl : Time::Span? = nil) : Int32?
    end
  end

  def self.app : Azu::App
    app = Azu::App.new
    app.config.auth.enabled = true
    app.config.auth.authenticator = Azu::Auth::BearerAuthenticator.new({"reader" => Azu::Auth::Identity.new("reader-1"), "other" => Azu::Auth::Identity.new("other-1")})
    app.routes do
      get "/weather", WeatherEndpoint, public: true
      post "/alerts", AlertEndpoint, public: false
      post "/forecasts", ForecastEndpoint, public: true
      post "/resets", ResetEndpoint, public: true
      post "/purges", PurgeEndpoint, public: true
    end
    app
  end

  def self.client(on_client : Azu::MCP::OnClient? = nil, list_ttl : Time::Span = 5.minutes, approval : Azu::MCP::Approval? = nil, client_confirm : Azu::MCP::ClientConfirm? = nil) : Azu::Testing::Client
    app = self.app
    handlers = [
      Azu::Handler::Rescuer.new,
      Azu::Handler::Authentication.new(app.config),
      Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("weather", "1.0.0"), instructions: "Ask about the weather",
        on_client: on_client, list_ttl: list_ttl, approval: approval, client_confirm: client_confirm),
    ] of HTTP::Handler
    Azu::Testing::Client.new(app, handlers)
  end

  def self.headers(method : String, name : String? = nil, version : String? = VERSION) : HTTP::Headers
    headers = HTTP::Headers{"Content-Type" => "application/json", "Authorization" => "Bearer reader", "Mcp-Method" => method}
    headers["MCP-Protocol-Version"] = version if version
    headers["Mcp-Name"] = name if name
    headers
  end

  def self.meta(capabilities : String)
    META.merge({"io.modelcontextprotocol/clientCapabilities" => JSON.parse(capabilities)})
  end

  # A body sent as it is written.
  def self.post(client, body : String, headers : HTTP::Headers = headers("tools/list"))
    client.post("/mcp", headers: headers, body: body)
  end

  # A request as a client of the new protocol sends it; `headers` and `meta` replace what it would send.
  def self.rpc(client, method : String, params = {} of String => JSON::Any, *, meta = META, headers : HTTP::Headers? = nil)
    params = JSON.parse(params.to_json).as_h
    headers ||= headers(method, params["name"]?.try(&.as_s))
    body = {"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params.merge({"_meta" => JSON.parse(meta.to_json)})}
    client.post("/mcp", headers: headers, body: body.to_json)
  end

  def self.weather(client, headers : HTTP::Headers? = nil)
    rpc(client, "tools/call", {"name" => "get_weather", "arguments" => {"location" => "Seattle, WA"}}, headers: headers)
  end
end

private def error_of(response, status : Int32) : JSON::Any
  response.status_code.should eq status
  response.json["id"].should eq 1
  response.json["error"]
end

private def with_task_backend(backend : Azu::MCP::TaskBackend?, &)
  before = Azu::MCP.tasks
  Azu::MCP.tasks = backend
  yield
ensure
  Azu::MCP.tasks = before
end

# `client_confirm`: the call "reset" as a client that can show forms sends it.
private def reset(client, extra = {} of String => JSON::Any, *, location = "x", token = "reader", capabilities = %({"elicitation": {}}), tool = "reset")
  headers = MCPModernSpec.headers("tools/call", tool)
  headers["Authorization"] = "Bearer #{token}"
  params = {"name" => JSON::Any.new(tool), "arguments" => JSON.parse({location: location}.to_json)}
  MCPModernSpec.rpc(client, "tools/call", params.merge(extra), meta: MCPModernSpec.meta(capabilities), headers: headers)
end

private def answering(state : JSON::Any, action : String?) : Hash(String, JSON::Any)
  answer = {"requestState" => state}
  answer["inputResponses"] = JSON.parse(%({"confirm": {"action": "#{action}", "content": {}}})) if action
  answer
end

private def confirming(**options) : Azu::MCP::ClientConfirm
  Azu::MCP::ClientConfirm.new("a secret of the specs, long enough", **options)
end

describe "MCP protocol 2026-07-28" do
  # Whatever another spec file loaded: this server runs no tasks unless an example says so.
  around_each { |example| with_task_backend(nil) { example.run } }

  describe "requests" do
    it "calls a tool without a handshake, as the signed-in caller" do
      response = MCPModernSpec.weather(MCPModernSpec.client)
      response.status_code.should eq 200
      result = response.json["result"]
      result["resultType"].should eq "complete"
      result["isError"].should be_false
      result["structuredContent"]["location"].should eq "Seattle, WA"
      result["structuredContent"]["asked_by"].should eq "reader-1"
      result["_meta"]["io.modelcontextprotocol/serverInfo"].should eq({"name" => "weather", "version" => "1.0.0"})
    end

    it "keeps the route's access rules and validation" do
      client = MCPModernSpec.client
      refused = MCPModernSpec.rpc(client, "tools/call", {"name" => "alert", "arguments" => {"location" => "x"}}).json["result"]
      refused["isError"].should be_true
      refused["content"][0]["text"].as_s.should contain "Insufficient permissions"

      invalid = MCPModernSpec.rpc(client, "tools/call", {"name" => "get_weather", "arguments" => {"location" => ""}}).json["result"]
      invalid["isError"].should be_true
      invalid["resultType"].should eq "complete"
    end

    it "answers server/discover" do
      result = MCPModernSpec.rpc(MCPModernSpec.client, "server/discover").json["result"]
      result["supportedVersions"].as_a.map(&.as_s).should eq ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26"]
      result["capabilities"].should eq({"tools" => {"listChanged" => false}})
      result["instructions"].should eq "Ask about the weather"
      result["ttlMs"].should eq 300_000
      result["cacheScope"].should eq "private"
      result["resultType"].should eq "complete"
    end

    it "lists the tools by name, for a private cache" do
      result = MCPModernSpec.rpc(MCPModernSpec.client(list_ttl: 1.second), "tools/list").json["result"]
      result["tools"].as_a.map(&.["name"].as_s).should eq %w(alert build_forecast get_weather purge reset)
      result["tools"].as_a.any?(&.as_h.has_key?("execution")).should be_false
      result["ttlMs"].should eq 1000
      result["cacheScope"].should eq "private"
    end

    it "tells on_client who asks, on every request" do
      seen = [] of String
      hook = Azu::MCP::OnClient.new { |client, context| seen << "#{client.name} #{client.version} as #{context.principal.try(&.id)}" }
      client = MCPModernSpec.client(hook)
      MCPModernSpec.rpc(client, "server/discover")
      MCPModernSpec.weather(client)
      MCPModernSpec.rpc(client, "tools/list", meta: MCPModernSpec::META.reject("io.modelcontextprotocol/clientInfo"))
      seen.should eq ["ExampleClient 1.0.0 as reader-1", "ExampleClient 1.0.0 as reader-1", "  as reader-1"]
    end

    it "accepts a notification with 202 and no body" do
      body = {"jsonrpc" => "2.0", "method" => "notifications/cancelled", "params" => {"_meta" => MCPModernSpec::META}}
      response = MCPModernSpec.client.post("/mcp", headers: MCPModernSpec.headers("notifications/cancelled"), body: body.to_json)
      response.status_code.should eq 202
      response.body.should be_empty
    end

    it "asks for approval before a confirm: tool runs" do
      call = {"name" => "reset", "arguments" => {"location" => "x"}}
      refused = MCPModernSpec.rpc(MCPModernSpec.client, "tools/call", call).json["result"]
      refused["isError"].should be_true
      refused["content"][0]["text"].as_s.should contain "approval"

      approve = Azu::MCP::Approval.new { |_tool, _arguments, _context| true }
      MCPModernSpec.rpc(MCPModernSpec.client(approval: approve), "tools/call", call).json["result"]["isError"].should be_false
    end

    it "ignores a task of the earlier protocol" do
      call = {"name" => "get_weather", "arguments" => {"location" => "x"}, "task" => {"ttl" => 1}}
      result = MCPModernSpec.rpc(MCPModernSpec.client, "tools/call", call).json["result"]
      result["resultType"].should eq "complete"
      result["structuredContent"]["location"].should eq "x"
    end

    it "leaves a backend of the earlier protocol out: no tasks, and a tool that needs one says so" do
      with_task_backend(MCPModernSpec::NoTasks.new) do
        client = MCPModernSpec.client
        meta = MCPModernSpec.meta(%({"extensions": {"io.modelcontextprotocol/tasks": {}}}))
        MCPModernSpec.rpc(client, "server/discover", meta: meta).json["result"]["capabilities"].as_h.has_key?("extensions").should be_false
        call = {"name" => "build_forecast", "arguments" => {"location" => "x"}}
        result = MCPModernSpec.rpc(client, "tools/call", call, meta: meta).json["result"]
        result["isError"].should be_true
        result["content"][0]["text"].as_s.should contain "only as a task"
      end
    end

    it "tells a client without tasks that a tool runs only as one" do
      with_task_backend(MCPModernSpec::ExtensionTasks.new) do
        call = {"name" => "build_forecast", "arguments" => {"location" => "x"}}
        error = error_of(MCPModernSpec.rpc(MCPModernSpec.client, "tools/call", call), 400)
        error["code"].should eq -32021
        error["data"]["requiredCapabilities"].should eq({"extensions" => {"io.modelcontextprotocol/tasks" => {} of String => String}})
      end
    end

    it "has no tasks and says nothing of them when the server runs none" do
      client = MCPModernSpec.client
      meta = MCPModernSpec.meta(%({"extensions": {"io.modelcontextprotocol/tasks": {}}}))
      MCPModernSpec.rpc(client, "server/discover", meta: meta).json["result"]["capabilities"].as_h.has_key?("extensions").should be_false
      headers = MCPModernSpec.headers("tasks/get", "t")
      error_of(MCPModernSpec.rpc(client, "tasks/get", {"taskId" => "t"}, meta: meta, headers: headers), 404)["code"].should eq -32601
      call = {"name" => "build_forecast", "arguments" => {"location" => "x"}}
      MCPModernSpec.rpc(client, "tools/call", call, meta: meta).json["result"]["resultType"].should eq "complete"
    end
  end

  describe "errors" do
    it "refuses a header that is missing or differs from the body with -32020" do
      client = MCPModernSpec.client
      wrong = {
        MCPModernSpec.headers("tools/call", "get_weather", version: nil),
        MCPModernSpec.headers("tools/call", "get_weather", version: "2025-11-25"),
        MCPModernSpec.headers("tools/list", "get_weather"),
        MCPModernSpec.headers("tools/call", "alert"),
        MCPModernSpec.headers("tools/call"),
        MCPModernSpec.headers("tools/call", "Get_Weather"),
        MCPModernSpec.headers("tools/call", "=?base64?%%%?="),
      }
      wrong.each { |headers| error_of(MCPModernSpec.weather(client, headers), 400)["code"].should eq -32020 }

      without_method = MCPModernSpec.headers("tools/call", "get_weather")
      without_method.delete("Mcp-Method")
      error_of(MCPModernSpec.weather(client, without_method), 400)["message"].as_s.should contain "Mcp-Method"
    end

    it "reads a Base64 Mcp-Name before it compares" do
      client = MCPModernSpec.client
      encoded = "=?base64?#{Base64.strict_encode("get_weather")}?="
      MCPModernSpec.weather(client, MCPModernSpec.headers("tools/call", encoded)).json["result"]["isError"].should be_false

      other = "=?base64?#{Base64.strict_encode("alert")}?="
      error_of(MCPModernSpec.weather(client, MCPModernSpec.headers("tools/call", other)), 400)["code"].should eq -32020
    end

    it "names the versions it speaks when it does not speak the client's" do
      meta = MCPModernSpec::META.merge({"io.modelcontextprotocol/protocolVersion" => JSON::Any.new("2027-01-01")})
      error = error_of(MCPModernSpec.rpc(MCPModernSpec.client, "tools/list", meta: meta,
        headers: MCPModernSpec.headers("tools/list", version: "2027-01-01")), 400)
      error["code"].should eq -32022
      error["data"]["requested"].should eq "2027-01-01"
      error["data"]["supported"].as_a.map(&.as_s).should eq Azu::MCP::SUPPORTED_VERSIONS

      no_header = MCPModernSpec.rpc(MCPModernSpec.client, "tools/list", meta: meta, headers: MCPModernSpec.headers("tools/list", version: nil))
      error_of(no_header, 400)["code"].should eq -32022
      no_meta = MCPModernSpec.post(MCPModernSpec.client, %({"jsonrpc": "2.0", "id": 1, "method": "tools/list"}),
        MCPModernSpec.headers("tools/list", version: "1999-01-01"))
      error_of(no_meta, 400)["code"].should eq -32022
      notice = MCPModernSpec.post(MCPModernSpec.client, %({"jsonrpc": "2.0", "method": "notifications/cancelled"}),
        MCPModernSpec.headers("notifications/cancelled", version: "1999-01-01"))
      notice.status_code.should eq 400
      notice.json["error"]["code"].should eq -32022
    end

    it "refuses _meta and params that are not what they should be" do
      client = MCPModernSpec.client
      key = "io.modelcontextprotocol"
      {
        %({"_meta": {"#{key}/protocolVersion": null}})                                          => -32602,
        %({"_meta": {"#{key}/protocolVersion": 7}})                                             => -32602,
        %({"_meta": {"#{key}/protocolVersion": "2025-11-25"}})                                  => -32020,
        %({"_meta": {"#{key}/protocolVersion": "2026-07-28", "#{key}/clientCapabilities": []}}) => -32602,
        %({"_meta": "text"})                                                                    => -32602,
        %([1])                                                                                  => -32602,
      }.each do |params, code|
        response = MCPModernSpec.post(client, %({"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": #{params}}))
        error_of(response, 400)["code"].should eq code
      end
    end

    it "refuses a request whose id is null" do
      body = {"jsonrpc" => "2.0", "id" => nil, "method" => "tools/list", "params" => {"_meta" => MCPModernSpec::META}}
      response = MCPModernSpec.post(MCPModernSpec.client, body.to_json)
      response.status_code.should eq 400
      response.json["error"]["code"].should eq -32600
    end

    it "refuses a page of another origin" do
      headers = MCPModernSpec.headers("tools/list").tap(&.["Origin"] = "https://evil.example")
      MCPModernSpec.rpc(MCPModernSpec.client, "tools/list", headers: headers).status_code.should eq 403
    end

    it "refuses a request without a required _meta field with -32602" do
      %w(protocolVersion clientCapabilities).each do |field|
        meta = MCPModernSpec::META.reject("io.modelcontextprotocol/#{field}")
        error = error_of(MCPModernSpec.rpc(MCPModernSpec.client, "tools/list", meta: meta), 400)
        error["code"].should eq -32602
        error["message"].as_s.should contain field
      end
    end

    it "answers 404 and -32601 to a method it does not have, the earlier protocol's included" do
      client = MCPModernSpec.client
      %w(initialize ping tasks/get tasks/list resources/list subscriptions/listen).each do |method|
        error_of(MCPModernSpec.rpc(client, method), 404)["code"].should eq -32601
      end
    end

    it "answers -32602 to an unknown tool" do
      MCPModernSpec.rpc(MCPModernSpec.client, "tools/call", {"name" => "nope"}).json["error"]["code"].should eq -32602
    end

    it "refuses a message that is not JSON-RPC 2.0" do
      body = {"id" => 1, "method" => "tools/list", "params" => {"_meta" => MCPModernSpec::META}}
      response = MCPModernSpec.client.post("/mcp", headers: MCPModernSpec.headers("tools/list"), body: body.to_json)
      error_of(response, 400)["code"].should eq -32600
    end
  end

  describe "client_confirm" do
    it "asks the person in the client, and runs the tool once when they accept" do
      client = MCPModernSpec.client(client_confirm: confirming)
      asked = reset(client).json["result"]
      asked["resultType"].should eq "input_required"
      asked["_meta"]["io.modelcontextprotocol/serverInfo"]["name"].should eq "weather"
      question = asked["inputRequests"]["confirm"]
      question["method"].should eq "elicitation/create"
      question["params"]["mode"].should eq "form"
      question["params"]["message"].as_s.should contain %(Arguments: {"location":"x"})
      asked["requestState"].as_s.should_not contain "reader-1"

      accepted = reset(client, answering(asked["requestState"], "accept")).json["result"]
      accepted["resultType"].should eq "complete"
      accepted["structuredContent"]["location"].should eq "x"

      again = reset(client, answering(asked["requestState"], "accept")).json["error"]
      again["code"].should eq -32602
      again["message"].as_s.should contain "already used"
    end

    it "does not run the tool when the person declines, nor after" do
      client = MCPModernSpec.client(client_confirm: confirming)
      %w(decline cancel).each do |action|
        state = reset(client).json["result"]["requestState"]
        refused = reset(client, answering(state, action)).json["result"]
        refused["isError"].should be_true
        refused["content"][0]["text"].as_s.should contain "did not allow"
        reset(client, answering(state, "accept")).json["error"]["code"].should eq -32602
      end
    end

    it "asks again when the answer is missing" do
      client = MCPModernSpec.client(client_confirm: confirming)
      state = reset(client).json["result"]["requestState"]
      reset(client, answering(state, nil)).json["result"]["resultType"].should eq "input_required"
      # An answer without the state of its question counts for nothing.
      reset(client, {"inputResponses" => JSON.parse(%({"confirm": {"action": "accept"}}))}).json["result"]["resultType"].should eq "input_required"
    end

    it "refuses a state made for another caller, tool or arguments, or by another secret" do
      client = MCPModernSpec.client(client_confirm: confirming)
      state = reset(client).json["result"]["requestState"]
      reset(client, answering(state, "accept"), token: "other").json["error"]["code"].should eq -32602
      reset(client, answering(state, "accept"), location: "y").json["error"]["code"].should eq -32602
      reset(client, answering(state, "accept"), tool: "purge").json["error"]["code"].should eq -32602

      forged = MCPModernSpec.client(client_confirm: Azu::MCP::ClientConfirm.new("another secret"))
      reset(client, answering(reset(forged).json["result"]["requestState"], "accept")).json["error"]["code"].should eq -32602
      ["", "x.y", 7, nil].each do |junk|
        reset(client, answering(JSON.parse(junk.to_json), "accept")).json["error"]["code"].should eq -32602
      end
      # None of these used the question up.
      reset(client, answering(state, "accept")).json["result"]["isError"].should be_false
    end

    it "refuses an answer that comes too late" do
      with_fake_clock do |clock|
        client = MCPModernSpec.client(client_confirm: confirming(ttl: 1.minute))
        state = reset(client).json["result"]["requestState"]
        clock.advance(2.minutes)
        reset(client, answering(state, "accept")).json["error"]["message"].as_s.should contain "expired"
      end
    end

    it "takes the same arguments in another order for the same call" do
      confirm = confirming
      tool = Azu::MCP::Catalog.new(MCPModernSpec.app)["reset"]?.not_nil!
      one = JSON.parse(%({"a": {"x": 1, "y": [{"p": 1, "q": 2}]}, "b": 2})).as_h
      two = JSON.parse(%({"b": 2, "a": {"y": [{"q": 2, "p": 1}], "x": 1}})).as_h
      state = JSON::Any.new(confirm.ask(tool, one, nil)["requestState"].as(String))
      confirm.answer(state, JSON.parse(%({"confirm": {"action": "accept"}})), tool, two, nil).should be_true
    end

    it "refuses arguments too long to show, rather than hide part of them" do
      refused = reset(MCPModernSpec.client(client_confirm: confirming), location: "z" * 4000).json["result"]
      refused["isError"].should be_true
      refused["content"][0]["text"].as_s.should contain "too long to show"
      refused.as_h.has_key?("requestState").should be_false
    end

    it "runs the tool once for two answers at the same time, and never when the store is down" do
      client = MCPModernSpec.client(client_confirm: confirming)
      state = reset(client).json["result"]["requestState"]
      answers = ::Channel(Bool).new(2)
      2.times { spawn { answers.send(reset(client, answering(state, "accept")).json.as_h.has_key?("result")) } }
      [answers.receive, answers.receive].count(true).should eq 1

      down = MCPModernSpec.client(client_confirm: confirming(store: MCPModernSpec::DownStore.new))
      state = reset(down).json["result"]["requestState"]
      reset(down, answering(state, "accept")).json["error"]["code"].should eq -32602
    end

    it "needs a client that can show a form" do
      client = MCPModernSpec.client(client_confirm: confirming)
      [%({}), %({"elicitation": {"url": {}}})].each do |capabilities|
        error = error_of(reset(client, capabilities: capabilities), 400)
        error["code"].should eq -32021
        error["data"]["requiredCapabilities"].should eq({"elicitation" => {} of String => String})
      end
      reset(client, capabilities: %({"elicitation": {"form": {}, "url": {}}})).json["result"]["resultType"].should eq "input_required"
    end

    it "never answers for the person a task waits for in the app" do
      client = MCPModernSpec.client(client_confirm: confirming)
      with_task_backend(MCPModernSpec::NoTasks.new) do
        refused = reset(client, tool: "purge").json["result"]
        refused["isError"].should be_true
        refused["content"][0]["text"].as_s.should contain "approval"
      end

      client = MCPModernSpec.client(client_confirm: confirming)
      with_task_backend(MCPModernSpec::ExtensionTasks.new) do
        reset(client, tool: "purge").json["result"]["isError"].should be_true
        both = %({"elicitation": {}, "extensions": {"io.modelcontextprotocol/tasks": {}}})
        reset(client, tool: "purge", capabilities: both).json["result"]["resultType"].should eq "task"
      end
    end

    it "leaves the earlier protocol's calls refused" do
      call = {"jsonrpc" => "2.0", "id" => 1, "method" => "tools/call", "params" => {"name" => "reset", "arguments" => {"location" => "x"}}}
      headers = HTTP::Headers{"Content-Type" => "application/json", "Authorization" => "Bearer reader"}
      MCPModernSpec.client(client_confirm: confirming).post("/mcp", headers: headers, body: call.to_json).json["result"]["isError"].should be_true
    end

    it "is not combined with approval, and needs a secret" do
      approve = Azu::MCP::Approval.new { |_tool, _arguments, _context| true }
      expect_raises(ArgumentError, /not both/) { MCPModernSpec.client(approval: approve, client_confirm: confirming) }
      expect_raises(ArgumentError, /not both/) do
        app = MCPModernSpec.app
        Azu::MCP::Server.new(app, Azu::MCP::Info.new("w", "1"), Azu::MCP::Catalog.new(app), approval: approve, client_confirm: confirming)
      end
      expect_raises(ArgumentError, /secret/) { Azu::MCP::ClientConfirm.new("") }
    end
  end

  describe "beside the earlier protocol" do
    it "answers each client in its own protocol" do
      client = MCPModernSpec.client
      headers = HTTP::Headers{"Content-Type" => "application/json", "Authorization" => "Bearer reader"}
      hello = {"jsonrpc" => "2.0", "id" => 1, "method" => "initialize", "params" => {"protocolVersion" => "2026-07-28"}}
      result = client.post("/mcp", headers: headers, body: hello.to_json).json["result"]
      result["protocolVersion"].should eq "2025-11-25"

      headers["MCP-Protocol-Version"] = "2025-11-25"
      listed = client.post("/mcp", headers: headers, body: {"jsonrpc" => "2.0", "id" => 2, "method" => "tools/list"}.to_json)
      listed.status_code.should eq 200
      listed.json["result"].as_h.keys.should eq ["tools"]
      MCPModernSpec.rpc(client, "tools/list").json["result"]["resultType"].should eq "complete"
    end
  end

  it "refuses a negative list_ttl" do
    expect_raises(ArgumentError, /list_ttl/) { MCPModernSpec.client(list_ttl: -1.second) }
  end
end
