require "../spec_helper"
require "../../src/azu/mcp/mcp"
require "../../src/azu/testing/testing"

module MCPSpec
  struct Address
    include JSON::Serializable
    include URI::Params::Serializable

    getter city : String

    def initialize(@city : String)
    end
  end

  struct Post
    include Azu::Response
    include JSON::Serializable

    getter id : Int64
    getter title : String
    getter author : String?

    def initialize(@id : Int64, @title : String, @author : String? = nil)
    end

    def render
      to_json
    end
  end

  struct CreateRequest
    include Azu::Request

    getter title : String
    getter tags : Array(String) = [] of String
    getter address : Address?

    validate title, presence: true, size: 3..80

    def initialize(@title = "")
    end
  end

  struct SearchRequest
    include Azu::Request

    getter q : String = ""
    getter page : Int32 = 1

    validate page, gte: 1

    def initialize(@q = "", @page = 1)
    end
  end

  struct ShowRequest
    include Azu::Request

    getter id : Int64

    def initialize(@id = 0_i64)
    end
  end

  struct WorkRequest
    include Azu::Request

    @[Azu::Doc("How long to wait for work, in seconds")]
    getter wait : Int32 = 20

    validate wait, gte: 0, lte: 50

    def initialize(@wait = 20)
    end
  end

  struct WorkEndpoint
    include Azu::Endpoint(WorkRequest, Post)

    mcp_tool "wait_for_work", arguments: {wait_seconds: "wait"}, read_only: false, destructive: false

    def call : Post
      content_type "application/json"
      Post.new(work_request.wait.to_i64, "waited")
    end
  end

  struct ReviewEndpoint
    include Azu::Endpoint(Azu::BareRequest, Post)

    mcp_tool "get_review", arguments: {"review" => "number"}

    def call : Post
      content_type "application/json"
      Post.new(params["number"].to_s.lchop("V-").to_i64, "review")
    end
  end

  struct Triage
    include Azu::Request

    getter severity : Int32
    getter summary : String

    validate severity, gte: 1, lte: 4
    validate summary, presence: true

    def initialize(@severity = 1, @summary = "")
    end
  end

  struct CreateEndpoint
    include Azu::Endpoint(CreateRequest, Post)

    description "Publish a post"
    require_permissions :posts_write
    mcp_tool "create_post", idempotent: false

    def call : Post
      content_type "application/json"
      Post.new(1, create_request.title, principal!.id)
    end
  end

  struct SearchEndpoint
    include Azu::Endpoint(SearchRequest, Post)

    mcp_tool title: "Search posts"

    def call : Post
      content_type "application/json"
      Post.new(search_request.page.to_i64, "q=#{search_request.q}")
    end
  end

  struct ShowEndpoint
    include Azu::Endpoint(ShowRequest, Post)

    mcp_tool "show_post"

    def call : Post
      content_type "application/json"
      Post.new(show_request.id, "shown")
    end
  end

  struct DeleteEndpoint
    include Azu::Endpoint(ShowRequest, Azu::Response::Empty)

    mcp_tool "delete_post", confirm: true

    def call : Azu::Response::Empty
      Azu::Response::Empty.new
    end
  end

  struct BrokenAliasEndpoint
    include Azu::Endpoint(SearchRequest, Post)

    mcp_tool "broken", arguments: {query: "nothing"}

    def call : Post
      Post.new(0, "")
    end
  end

  # Not a tool: no `mcp_tool`.
  struct HiddenEndpoint
    include Azu::Endpoint(ShowRequest, Post)

    def call : Post
      Post.new(0, "hidden")
    end
  end

  WRITER = Azu::Auth::Identity.new("writer-1", permissions: ["posts_write"])
  READER = Azu::Auth::Identity.new("reader-1")

  def self.app : Azu::App
    app = Azu::App.new
    app.config.auth.enabled = true
    app.config.auth.authenticator = Azu::Auth::BearerAuthenticator.new({"writer" => WRITER, "reader" => READER})
    app.routes do
      post "/posts", CreateEndpoint, public: false
      get "/posts", SearchEndpoint, public: true
      get "/posts/:id", ShowEndpoint, public: true
      delete "/posts/:id", DeleteEndpoint, public: true
      get "/hidden/:id", HiddenEndpoint, public: true
      post "/work", WorkEndpoint, public: true
      get "/reviews/:number", ReviewEndpoint, public: true
    end
    app
  end

  def self.client(approval : Azu::MCP::Approval? = nil, on_initialize : Azu::MCP::OnInitialize? = nil) : Azu::Testing::Client
    app = self.app
    handlers = [
      Azu::Handler::Rescuer.new,
      Azu::Handler::Authentication.new(app.config),
      Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("posts", "1.0.0"), instructions: "Posts of the blog", approval: approval, on_initialize: on_initialize),
    ] of HTTP::Handler
    Azu::Testing::Client.new(app, handlers)
  end

  def self.rpc(client : Azu::Testing::Client, method : String, params = nil, token : String? = "reader", id = 1)
    message = {"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params}
    headers = HTTP::Headers{"Content-Type" => "application/json"}
    headers["Authorization"] = "Bearer #{token}" if token
    client.post("/mcp", headers: headers, body: message.to_json)
  end

  def self.tools(client : Azu::Testing::Client) : Hash(String, JSON::Any)
    rpc(client, "tools/list").json["result"]["tools"].as_a.to_h { |tool| {tool["name"].as_s, tool} }
  end
end

describe Azu::MCP do
  describe "initialize" do
    it "negotiates the protocol version and names the server" do
      client = MCPSpec.client
      result = MCPSpec.rpc(client, "initialize", {"protocolVersion" => "2025-06-18", "capabilities" => {} of String => String}).json["result"]
      result["protocolVersion"].should eq "2025-06-18"
      result["serverInfo"]["name"].should eq "posts"
      result["capabilities"]["tools"]["listChanged"].should be_false
      result["instructions"].should eq "Posts of the blog"

      unknown = MCPSpec.rpc(client, "initialize", {"protocolVersion" => "1999-01-01"}).json["result"]
      unknown["protocolVersion"].should eq Azu::MCP::PROTOCOL_VERSIONS.first
    end

    it "tells on_initialize which client connected" do
      seen = [] of String
      hook = Azu::MCP::OnInitialize.new { |client, context| seen << "#{client.name} #{client.version} as #{context.principal.try(&.id)}" }
      MCPSpec.rpc(MCPSpec.client(on_initialize: hook), "initialize", {"protocolVersion" => "2025-11-25", "clientInfo" => {"name" => "claude-code", "version" => "2.1"}})
      seen.should eq ["claude-code 2.1 as reader-1"]
    end

    it "does not answer a notification" do
      client = MCPSpec.client
      response = client.post("/mcp", headers: HTTP::Headers{"Content-Type" => "application/json", "Authorization" => "Bearer reader"},
        body: {"jsonrpc" => "2.0", "method" => "notifications/initialized"}.to_json)
      response.status_code.should eq 202
      response.body.should be_empty
    end
  end

  describe "tools/list" do
    it "lists only the endpoints that declare mcp_tool, named and described" do
      tools = MCPSpec.tools(MCPSpec.client)
      tools.keys.sort.should eq %w(create_post delete_post get_review mcp_spec_search show_post wait_for_work)
      tools["create_post"]["description"].should eq "Publish a post"
      tools["mcp_spec_search"]["title"].should eq "Search posts"
      tools["delete_post"]["description"].as_s.should contain "approval"
    end

    it "describes the arguments with the contract's fields and validate rules" do
      create = MCPSpec.tools(MCPSpec.client)["create_post"]
      schema = create["inputSchema"]
      schema["type"].should eq "object"
      schema["properties"]["title"]["minLength"].should eq 3
      schema["properties"]["title"]["maxLength"].should eq 80
      schema["required"].as_a.should contain "title"
      # A nested contract type is self-contained: its schema moved into $defs.
      ref = schema["properties"]["address"].to_json
      ref.should contain "#/$defs/"
      ref.should_not contain "#/components"
      schema["$defs"].as_h.keys.any?(&.ends_with?("Address")).should be_true
    end

    it "requires the path's parameters and gives the response as the output schema" do
      show = MCPSpec.tools(MCPSpec.client)["show_post"]
      show["inputSchema"]["required"].as_a.should contain "id"
      output = show["outputSchema"]
      output["type"].should eq "object"
      output["properties"]["title"]["type"].should eq "string"
    end

    it "derives hints from the method unless the endpoint says otherwise" do
      tools = MCPSpec.tools(MCPSpec.client)
      tools["mcp_spec_search"]["annotations"]["readOnlyHint"].should be_true
      tools["delete_post"]["annotations"]["destructiveHint"].should be_true
      tools["delete_post"]["annotations"]["idempotentHint"].should be_true
      tools["create_post"]["annotations"]["readOnlyHint"].should be_false
      tools["create_post"]["annotations"]["idempotentHint"].should be_false
      tools["create_post"]["annotations"].as_h.has_key?("destructiveHint").should be_false
    end
  end

  describe "argument names and descriptions" do
    it "gives a field's Azu::Doc as its description, in the tool and in OpenAPI" do
      work = MCPSpec.tools(MCPSpec.client)["wait_for_work"]
      work["inputSchema"]["properties"]["wait_seconds"]["description"].should eq "How long to wait for work, in seconds"
      work["inputSchema"]["properties"]["wait_seconds"]["maximum"].should eq 50
      work["inputSchema"]["properties"].as_h.has_key?("wait").should be_false
      work["inputSchema"]["additionalProperties"].should be_false

      document = JSON.parse(Azu::OpenAPI.document(MCPSpec.app, Azu::OpenAPI::Info.new("t", "1")).to_json)
      body = document["paths"]["/work"]["post"]["requestBody"]["content"]["application/json"]["schema"]
      body["properties"]["wait"]["description"].should eq "How long to wait for work, in seconds"
    end

    it "fills a route's field and path parameter from their aliases" do
      client = MCPSpec.client
      review = MCPSpec.tools(client)["get_review"]
      review["inputSchema"]["required"].as_a.should eq ["review"]

      MCPSpec.rpc(client, "tools/call", {"name" => "get_review", "arguments" => {"review" => "V-12"}}).json["result"]["structuredContent"]["id"].should eq 12
      MCPSpec.rpc(client, "tools/call", {"name" => "wait_for_work", "arguments" => {"wait_seconds" => 5}}).json["result"]["structuredContent"]["id"].should eq 5

      missing = MCPSpec.rpc(client, "tools/call", {"name" => "get_review", "arguments" => {} of String => String}).json["result"]
      missing["content"][0]["text"].as_s.should contain %("review")
    end

    it "refuses an argument the tool does not take, naming the ones it does" do
      client = MCPSpec.client
      wrong = MCPSpec.rpc(client, "tools/call", {"name" => "wait_for_work", "arguments" => {"wait" => 5}}).json["result"]
      wrong["isError"].should be_true
      wrong["content"][0]["text"].as_s.should eq "Unknown argument: wait. wait_for_work takes wait_seconds."
    end

    it "fails to build a catalog whose alias names no field" do
      app = Azu::App.new
      app.routes { get "/broken", MCPSpec::BrokenAliasEndpoint, public: true }
      expect_raises(ArgumentError, /neither a field/) { Azu::MCP::Catalog.new(app) }
    end
  end

  describe "tools/call" do
    it "runs the endpoint with the caller's principal and returns structured content" do
      client = MCPSpec.client
      result = MCPSpec.rpc(client, "tools/call", {"name" => "create_post", "arguments" => {"title" => "Hello agents"}}, token: "writer").json["result"]
      result["isError"].should be_false
      result["structuredContent"]["title"].should eq "Hello agents"
      result["structuredContent"]["author"].should eq "writer-1"
      JSON.parse(result["content"][0]["text"].as_s)["id"].should eq 1
    end

    it "applies the route's access rules to the agent" do
      client = MCPSpec.client
      # Without credentials the transport itself answers 401, which tells an MCP client to sign in.
      anonymous = MCPSpec.rpc(client, "tools/call", {"name" => "create_post", "arguments" => {"title" => "Hello"}}, token: nil)
      anonymous.status_code.should eq 401
      anonymous.headers["WWW-Authenticate"]?.should_not be_nil

      reader = MCPSpec.rpc(client, "tools/call", {"name" => "create_post", "arguments" => {"title" => "Hello"}}, token: "reader").json["result"]
      reader["isError"].should be_true
      reader["content"][0]["text"].as_s.should contain "403"
    end

    it "reports a validation failure as a tool error the agent can correct" do
      client = MCPSpec.client
      result = MCPSpec.rpc(client, "tools/call", {"name" => "create_post", "arguments" => {"title" => "no"}}, token: "writer").json["result"]
      result["isError"].should be_true
      result["content"][0]["text"].as_s.should contain "title"
      result.as_h.has_key?("structuredContent").should be_false
    end

    it "puts path parameters into the path and other arguments of a GET into the query" do
      client = MCPSpec.client
      show = MCPSpec.rpc(client, "tools/call", {"name" => "show_post", "arguments" => {"id" => 42}}).json["result"]
      show["structuredContent"]["id"].should eq 42

      search = MCPSpec.rpc(client, "tools/call", {"name" => "mcp_spec_search", "arguments" => {"q" => "crystal lang", "page" => 3}}).json["result"]
      search["structuredContent"]["title"].should eq "q=crystal lang"
      search["structuredContent"]["id"].should eq 3

      missing = MCPSpec.rpc(client, "tools/call", {"name" => "show_post", "arguments" => {} of String => String}).json["result"]
      missing["isError"].should be_true
      missing["content"][0]["text"].as_s.should contain %("id")
    end

    it "asks for approval before a confirm: tool runs" do
      refused = MCPSpec.rpc(MCPSpec.client, "tools/call", {"name" => "delete_post", "arguments" => {"id" => 1}}).json["result"]
      refused["isError"].should be_true
      refused["content"][0]["text"].as_s.should contain "approval"

      asked = [] of String
      approve = Azu::MCP::Approval.new { |tool, arguments, _context| asked << "#{tool.name}:#{arguments["id"]}"; true }
      allowed = MCPSpec.rpc(MCPSpec.client(approve), "tools/call", {"name" => "delete_post", "arguments" => {"id" => 7}}).json["result"]
      allowed["isError"].should be_false
      asked.should eq ["delete_post:7"]
    end

    it "answers JSON-RPC errors for an unknown tool or method" do
      client = MCPSpec.client
      MCPSpec.rpc(client, "tools/call", {"name" => "nope"}).json["error"]["code"].should eq -32602
      MCPSpec.rpc(client, "resources/list").json["error"]["code"].should eq -32601
    end
  end

  describe "transport" do
    # DNS rebinding: the page's own name now points at this server, so its Origin and the request's Host agree
    it "refuses a page on a domain name nobody listed, unless the request is authenticated" do
      ping = {"jsonrpc" => "2.0", "id" => 1, "method" => "ping"}.to_json
      headers = ->(host : String) { HTTP::Headers{"Content-Type" => "application/json", "Host" => host, "Origin" => "http://#{host}"} }
      serve = ->(origins : Array(String)) do
        app = MCPSpec.app
        handler = Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("posts", "1.0.0"), allowed_origins: origins)
        Azu::Testing::Client.new(app, [handler] of HTTP::Handler)
      end
      client = serve.call([] of String)
      ["evil.example:4000", "evil.example", "localhost.evil.example", "127.0.0.1.evil.example:4000", "evil-localhost", "127.1", "localhost.:4000"].each do |host|
        client.post("/mcp", headers: headers.call(host), body: ping).status_code.should eq 403
      end
      ["localhost:4000", "LOCALHOST", "app.localhost:4000", "127.0.0.1:4000", "192.168.1.5:4000", "[::1]:4000"].each do |host|
        client.post("/mcp", headers: headers.call(host), body: ping).status_code.should eq 200
      end

      # What a client that is not a browser sends
      client.post("/mcp", headers: headers.call("app.example").tap(&.delete("Origin")), body: ping).status_code.should eq 200
      serve.call(["http://app.example"]).post("/mcp", headers: headers.call("app.example"), body: ping).status_code.should eq 200

      signed_in = headers.call("app.example").tap(&.["Authorization"] = "Bearer reader")
      MCPSpec.client.post("/mcp", headers: signed_in, body: ping).status_code.should eq 200
    end

    it "refuses another origin, GET, a foreign protocol version and a non-JSON body" do
      client = MCPSpec.client
      json = HTTP::Headers{"Content-Type" => "application/json", "Authorization" => "Bearer reader"}
      ping = {"jsonrpc" => "2.0", "id" => 1, "method" => "ping"}.to_json

      client.post("/mcp", headers: json.dup.tap(&.["Origin"] = "https://evil.example"), body: ping).status_code.should eq 403
      client.post("/mcp", headers: json.dup.tap(&.["Origin"] = "http://localhost"), body: ping).status_code.should eq 200
      client.get("/mcp", headers: json).status_code.should eq 405
      client.post("/mcp", headers: json.dup.tap(&.["MCP-Protocol-Version"] = "1999-01-01"), body: ping).status_code.should eq 400
      client.post("/mcp", headers: json.dup.tap(&.["Content-Type"] = "text/plain"), body: ping).status_code.should eq 415
      client.post("/mcp", headers: json, body: "{").json["error"]["code"].should eq -32700
      client.post("/mcp", headers: json, body: "[#{ping}]").json["error"]["code"].should eq -32600
    end

    it "leaves other paths to the rest of the chain" do
      MCPSpec.client.get("/posts/5").json["title"].should eq "shown"
    end
  end
end

describe Azu::Structured do
  it "returns the value when the JSON passes the contract's rules" do
    result = Azu::Structured.parse(MCPSpec::Triage, %({"severity": 2, "summary": "Disk full"}))
    result.ok?.should be_true
    result.value!.severity.should eq 2
  end

  it "returns the broken rules, by field, without a value" do
    result = Azu::Structured.parse(MCPSpec::Triage, %({"severity": 9, "summary": ""}))
    result.value.should be_nil
    result.problems.map(&.field).sort.should eq %w(severity summary)
    expect_raises(Azu::Structured::Invalid, /severity/) { result.value! }
  end

  it "reports a missing field and a document that is not JSON" do
    Azu::Structured.parse(MCPSpec::Triage, %({"severity": 1})).problems.first.field.should eq "summary"
    Azu::Structured.parse(MCPSpec::Triage, "not json").problems.first.message.should contain "Not valid JSON"
  end

  it "gives the contract's JSON Schema with its rules" do
    schema = JSON.parse(Azu::Structured.schema(MCPSpec::Triage))
    schema["type"].should eq "object"
    schema["properties"]["severity"]["minimum"].should eq 1
    schema["properties"]["severity"]["maximum"].should eq 4
    schema["required"].as_a.map(&.as_s).sort.should eq %w(severity summary)
  end
end
