require "../../spec_helper"
require "../../../src/azu/mcp/mcp"

module AgentToolsSpec
  struct Out
    include Azu::Response

    def render
      "{}"
    end
  end

  struct ReadEndpoint
    include Azu::Endpoint(Azu::BareRequest, Out)

    get "/agent-tools/items"
    require_role :member
    mcp_tool "list_items"

    def call : Out
      Out.new
    end
  end

  struct ApproveEndpoint
    include Azu::Endpoint(Azu::BareRequest, Out)

    post "/agent-tools/items/:id/approve"
    require_role :member
    humans_only!
    mcp_tool "approve_item"

    def call : Out
      Out.new
    end
  end

  struct CommentEndpoint
    include Azu::Endpoint(Azu::BareRequest, Out)

    post "/agent-tools/items/:id/comments"
    require_role :member
    require_delegation "items:comment"
    mcp_tool "comment_item"

    def call : Out
      Out.new
    end
  end

  struct StatusEndpoint
    include Azu::Endpoint(Azu::BareRequest, Out)

    get "/agent-tools/status"
    require_role :member
    agents_allowed!
    mcp_tool "status"

    def call : Out
      Out.new
    end
  end

  def self.app(agents : Symbol = :allowed) : Azu::App
    app = Azu::App.new
    app.config.auth.roles = [:member]
    app.config.auth.agents = agents
    app.routes do
      endpoint ReadEndpoint
      endpoint ApproveEndpoint
      endpoint CommentEndpoint
      endpoint StatusEndpoint
    end
    app
  end
end

describe "Agent rules in MCP tools and OpenAPI" do
  it "leaves humans_only! routes out of the tools" do
    names = Azu::MCP::Catalog.new(AgentToolsSpec.app).tools.map(&.name)
    names.sort.should eq ["comment_item", "list_items", "status"]
  end

  it "under c.auth.agents = :opt_in offers only the routes that opt in" do
    names = Azu::MCP::Catalog.new(AgentToolsSpec.app(:opt_in)).tools.map(&.name)
    names.sort.should eq ["comment_item", "status"]
  end

  it "documents agent access as x-agent-access" do
    document = JSON.parse(Azu::OpenAPI.document(AgentToolsSpec.app, Azu::OpenAPI::Info.new("t", "1")).to_json)
    paths = document["paths"]

    paths["/agent-tools/items/{id}/approve"]["post"]["x-agent-access"].should eq "humans-only"
    paths["/agent-tools/items/{id}/comments"]["post"]["x-agent-access"].should eq "delegated"
    paths["/agent-tools/items/{id}/comments"]["post"]["x-required-delegation-scopes"].should eq ["items:comment"]
    paths["/agent-tools/status"]["get"]["x-agent-access"].should eq "allowed"
    paths["/agent-tools/items"]["get"]["x-agent-access"]?.should be_nil
  end

  it "checks a call in a process that never built a server, as a runs worker is" do
    app = AgentToolsSpec.app
    app.config.auth.enabled = true
    tool = Azu::MCP::Catalog.new(app)["list_items"]?.not_nil!
    call = ->(role : String) do
      caller = Azu::Auth::Identity.new("c1", roles: [role])
      Azu::MCP::Invocation.call(app, tool, {} of String => JSON::Any, principal: caller, headers: HTTP::Headers.new)["isError"]
    end
    call.call("stranger").should be_true
    call.call("member").should be_false
  end
end
