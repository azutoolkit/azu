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

  # Declared to run as a task.
  struct ForecastEndpoint
    include Azu::Endpoint(WeatherRequest, Weather)

    mcp_tool "build_forecast", task: :required

    def call : Weather
      content_type "application/json"
      Weather.new(weather_request.location)
    end
  end

  # Stands in for `azu/mcp/tasks`, which needs Redis: enough to say that the server runs tasks.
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

  def self.app : Azu::App
    app = Azu::App.new
    app.config.auth.enabled = true
    app.config.auth.authenticator = Azu::Auth::BearerAuthenticator.new({"reader" => Azu::Auth::Identity.new("reader-1")})
    app.routes do
      get "/weather", WeatherEndpoint, public: true
      post "/alerts", AlertEndpoint, public: false
      post "/forecasts", ForecastEndpoint, public: true
      post "/resets", ResetEndpoint, public: true
    end
    app
  end

  def self.client(on_client : Azu::MCP::OnClient? = nil, list_ttl : Time::Span = 5.minutes, approval : Azu::MCP::Approval? = nil) : Azu::Testing::Client
    app = self.app
    handlers = [
      Azu::Handler::Rescuer.new,
      Azu::Handler::Authentication.new(app.config),
      Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("weather", "1.0.0"), instructions: "Ask about the weather",
        on_client: on_client, list_ttl: list_ttl, approval: approval),
    ] of HTTP::Handler
    Azu::Testing::Client.new(app, handlers)
  end

  def self.headers(method : String, name : String? = nil, version : String? = VERSION) : HTTP::Headers
    headers = HTTP::Headers{"Content-Type" => "application/json", "Authorization" => "Bearer reader", "Mcp-Method" => method}
    headers["MCP-Protocol-Version"] = version if version
    headers["Mcp-Name"] = name if name
    headers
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

describe "MCP protocol 2026-07-28" do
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
      result["tools"].as_a.map(&.["name"].as_s).should eq %w(alert build_forecast get_weather reset)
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

    it "refuses a tool that runs only as a task, while the server runs tasks" do
      before = Azu::MCP.tasks
      begin
        Azu::MCP.tasks = MCPModernSpec::NoTasks.new
        result = MCPModernSpec.rpc(MCPModernSpec.client, "tools/call", {"name" => "build_forecast", "arguments" => {"location" => "x"}}).json["result"]
        result["isError"].should be_true
        result["content"][0]["text"].as_s.should contain "only as a task"
      ensure
        Azu::MCP.tasks = before
      end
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
