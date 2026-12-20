require "../../spec_helper"

module AgentAccessSpec
  struct Out
    include Azu::Response

    def initialize(@body : String)
    end

    def render
      @body
    end
  end

  struct ListEndpoint
    include Azu::Endpoint(Azu::Request, Out)

    get "/agent-access/reviews"
    require_role :member

    def call : Out
      Out.new("list:#{principal!.id}")
    end
  end

  struct ApproveEndpoint
    include Azu::Endpoint(Azu::Request, Out)

    post "/agent-access/reviews/:id/approve"
    require_role :member
    humans_only!

    def call : Out
      Out.new("approved:#{principal!.id}")
    end
  end

  struct CommentEndpoint
    include Azu::Endpoint(Azu::Request, Out)

    post "/agent-access/reviews/:id/comments"
    require_role :member
    require_delegation "reviews:comment"

    def call : Out
      Out.new("commented:#{principal!.id}")
    end
  end

  struct StatusEndpoint
    include Azu::Endpoint(Azu::Request, Out)

    get "/agent-access/status"
    require_role :member
    agents_allowed!

    def call : Out
      Out.new("status")
    end
  end
end

private def agent_access_app(agents : Symbol = :allowed) : Azu::App
  person = Azu::Auth::Identity.new("ada", roles: ["member"], permissions: ["reviews:comment"])
  bot = Azu::Auth::Agent.new("agent:ci", roles: ["member"], permissions: ["reviews:comment"])
  delegated = Azu::Auth::Agent.new("agent:helper", roles: ["member"], permissions: ["reviews:comment"],
    delegator: person)
  narrow = Azu::Auth::Agent.new("agent:reader", roles: ["member"], delegator: person)

  app = Azu::App.new
  app.config.error_format = Azu::ErrorFormat::Envelope
  app.config.auth.roles = [:member]
  app.config.auth.agents = agents
  app.config.auth.bearer({"person" => person, "bot" => bot, "delegated" => delegated, "narrow" => narrow} of String => Azu::Auth::Principal)
  app.routes do
    endpoint AgentAccessSpec::ListEndpoint
    endpoint AgentAccessSpec::ApproveEndpoint
    endpoint AgentAccessSpec::CommentEndpoint
    endpoint AgentAccessSpec::StatusEndpoint
  end
  app
end

private def call_as(app : Azu::App, token : String, method : String, path : String) : {Int32, String}
  headers = HTTP::Headers{"Authorization" => "Bearer #{token}"}
  request = HTTP::Request.new(method, path, headers)
  io = IO::Memory.new
  response = HTTP::Server::Response.new(io)
  app.dispatcher(app.default_handlers).call(HTTP::Server::Context.new(request, response))
  response.close
  raw = io.to_s
  {response.status_code, raw.includes?("\r\n\r\n") ? raw.split("\r\n\r\n", 2).last : raw}
end

private def error_code(body : String) : String
  JSON.parse(body)["error"]["code"].as_s
end

describe "Agent access rules" do
  it "lets a person and an agent reach a route that says nothing about agents" do
    app = agent_access_app
    call_as(app, "person", "GET", "/agent-access/reviews").should eq({200, "list:ada"})
    call_as(app, "bot", "GET", "/agent-access/reviews").should eq({200, "list:agent:ci"})
  end

  it "refuses agents, delegated or not, on a humans_only! route with humans_only" do
    app = agent_access_app
    call_as(app, "person", "POST", "/agent-access/reviews/1/approve").should eq({200, "approved:ada"})

    {"bot", "delegated"}.each do |token|
      status, body = call_as(app, token, "POST", "/agent-access/reviews/1/approve")
      status.should eq 403
      error_code(body).should eq "humans_only"
    end
  end

  it "asks an agent to act for a person holding the scopes on a require_delegation route" do
    app = agent_access_app
    call_as(app, "person", "POST", "/agent-access/reviews/1/comments").should eq({200, "commented:ada"})
    call_as(app, "delegated", "POST", "/agent-access/reviews/1/comments").should eq({200, "commented:agent:helper"})

    {"bot", "narrow"}.each do |token|
      status, body = call_as(app, token, "POST", "/agent-access/reviews/1/comments")
      status.should eq 403
      error_code(body).should eq "delegation_required"
    end
  end

  it "with c.auth.agents = :opt_in lets agents reach only routes that opt in" do
    app = agent_access_app(:opt_in)
    status, body = call_as(app, "bot", "GET", "/agent-access/reviews")
    status.should eq 403
    error_code(body).should eq "agents_not_allowed"

    call_as(app, "bot", "GET", "/agent-access/status").should eq({200, "status"})
    call_as(app, "delegated", "POST", "/agent-access/reviews/1/comments").should eq({200, "commented:agent:helper"})
    call_as(app, "person", "GET", "/agent-access/reviews").should eq({200, "list:ada"})
  end

  it "refuses an unknown agents mode" do
    expect_raises(ArgumentError, /agents/) { Azu::Auth::Configuration.new.agents = :sometimes }
  end
end

describe Azu::Access::Requirement do
  it "composes agent rules: humans_only wins, delegation scopes add up" do
    req = Azu::Access.agents_allowed & Azu::Access.humans_only
    req.agents.should eq :forbidden

    combined = Azu::Access.delegated("a") & Azu::Access.delegated("b")
    combined.delegation.should eq ["a", "b"]
    combined.agents.should be_nil

    (Azu::Access.role(:member) & Azu::Access.humans_only).summary.should eq "role `member` and people only"
    Azu::Access.delegated("x").summary.should eq "agents acting for a person with `x`"
  end

  it "does not let an agent satisfy humans_only through satisfied_by?" do
    agent = Azu::Auth::Agent.new("agent:x")
    Azu::Access.humans_only.satisfied_by?(agent).should be_false
    Azu::Access.humans_only.satisfied_by?(Azu::Auth::Identity.new("ada")).should be_true
  end
end
