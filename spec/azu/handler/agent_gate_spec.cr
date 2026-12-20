require "../../spec_helper"
require "../../../src/azu/testing/testing"

module AgentGateSpec
  struct Out
    include Azu::Response

    def initialize(@body : String)
    end

    def render
      @body
    end
  end

  struct WhoEndpoint
    include Azu::Endpoint(Azu::Request, Out)

    get "/gate-v1/whoami"
    require_role :agent

    def call : Out
      agent = principal!.as(Azu::Auth::Agent)
      Out.new(%({"id":"#{agent.agent_id}","supervisor":"#{agent.supervisor}"}))
    end
  end

  struct ActEndpoint
    include Azu::Endpoint(Azu::Request, Out)

    post "/gate-v1/act"
    require_role :agent

    def call : Out
      Out.new(%({"done":true}))
    end
  end

  struct ApproveEndpoint
    include Azu::Endpoint(Azu::Request, Out)

    post "/gate-v1/approve"
    require_role :agent
    humans_only!

    def call : Out
      Out.new(%({"approved":true}))
    end
  end

  struct OpenEndpoint
    include Azu::Endpoint(Azu::Request, Out)

    get "/gate-v1/openapi.json"
    public!

    def call : Out
      Out.new(%({"openapi":"3.1.0"}))
    end
  end
end

private TOKEN = "spc_" + "a" * 43

private def gate_app : {Azu::App, Azu::Handler::AgentGate, Array(String)}
  seen = [] of String
  agent = Azu::Auth::Agent.new("agent:7", name: "builder", roles: ["agent"], supervisor: "ada")
  gate = Azu::Handler::AgentGate.new(paths: ["/gate-mcp", "/gate-v1/"], prefix: "spc_",
    public_paths: ["/gate-v1/openapi.json"],
    rate_limits: Azu::Handler::Throttle::Limits.new(60, 30, 3),
    failure_limits: Azu::Handler::Throttle::Limits.new(60, 60, 2),
    on_seen: ->(seen_agent : Azu::Auth::Agent, _context : HTTP::Server::Context) { seen << seen_agent.agent_id; nil }) do |token, _context|
    agent if token == TOKEN
  end

  app = Azu::App.new
  app.config.error_format = Azu::ErrorFormat::Envelope
  app.config.auth.roles = [:agent]
  # Nothing but the gate can authenticate: no cookie, no other token gets anyone in.
  app.config.auth.authenticate { |_context| nil.as(Azu::Auth::Principal?) }
  app.routes do
    endpoint AgentGateSpec::WhoEndpoint
    endpoint AgentGateSpec::ActEndpoint
    endpoint AgentGateSpec::ApproveEndpoint
    endpoint AgentGateSpec::OpenEndpoint
  end
  {app, gate, seen}
end

private def gate_client(app : Azu::App, gate : Azu::Handler::AgentGate) : Azu::Testing::Client
  handlers = [Azu::Handler::RequestId.new, Azu::Handler::Rescuer.new, gate,
              Azu::Handler::Authentication.new(app.config)] of HTTP::Handler
  Azu::Testing::Client.new(app, handlers)
end

private def code_of(response : Azu::Testing::Response) : String
  JSON.parse(response.body)["error"]["code"].as_s
end

describe Azu::Handler::AgentGate do
  it "lets the agent with a known token through as the request's principal" do
    app, gate, seen = gate_app
    response = gate_client(app, gate).as_agent(TOKEN).get("/gate-v1/whoami")

    response.status_code.should eq 200
    JSON.parse(response.body).should eq JSON.parse(%({"id":"agent:7","supervisor":"ada"}))
    response.headers["Cache-Control"].should eq "no-store"
    seen.should eq ["agent:7"]
  end

  it "answers 401 in the JSON shape without a token, or with one it does not know" do
    app, gate, _ = gate_app
    client = gate_client(app, gate)
    {nil, "spc_" + "b" * 43, "not-a-token"}.each do |token|
      headers = token ? HTTP::Headers{"Authorization" => "Bearer #{token}"} : nil
      response = client.get("/gate-v1/whoami", headers: headers)
      response.status_code.should eq 401
      code_of(response).should eq "unauthorized"
      response.headers["WWW-Authenticate"].should eq %(Bearer realm="agents")
      response.headers["Cache-Control"].should eq "no-store"
      gate.reset
    end
  end

  it "never takes a cookie for a token" do
    app, gate, _ = gate_app
    response = gate_client(app, gate).get("/gate-v1/whoami", headers: HTTP::Headers{"Cookie" => "session=#{TOKEN}"})
    response.status_code.should eq 401
  end

  it "refuses a page of another site with 403 forbidden_origin, and lets its own host in" do
    app, gate, _ = gate_app
    client = gate_client(app, gate).as_agent(TOKEN)
    foreign = client.get("/gate-v1/whoami", headers: HTTP::Headers{"Origin" => "https://evil.example", "Host" => "app.example"})
    foreign.status_code.should eq 403
    code_of(foreign).should eq "forbidden_origin"

    own = client.get("/gate-v1/whoami", headers: HTTP::Headers{"Origin" => "https://app.example", "Host" => "app.example"})
    own.status_code.should eq 200
  end

  it "slows down an address that keeps sending unknown tokens, and an agent over its limit" do
    app, gate, _ = gate_app
    client = gate_client(app, gate)
    bad = HTTP::Headers{"Authorization" => "Bearer spc_#{"c" * 43}"}
    2.times { client.get("/gate-v1/whoami", headers: bad).status_code.should eq 401 }
    blocked = client.get("/gate-v1/whoami", headers: bad)
    blocked.status_code.should eq 429
    code_of(blocked).should eq "too_many_requests"
    blocked.headers["Retry-After"].to_i.should be > 0

    gate.reset
    agent = client.as_agent(TOKEN)
    3.times { agent.get("/gate-v1/whoami").status_code.should eq 200 }
    agent.get("/gate-v1/whoami").status_code.should eq 429
  end

  it "leaves paths it does not guard, and its public paths, to the rest of the chain" do
    app, gate, _ = gate_app
    client = gate_client(app, gate)
    open = client.get("/gate-v1/openapi.json")
    open.status_code.should eq 200
    gate.guarded?("/gate-v1/openapi.json").should be_false
    gate.guarded?("/gate-mcp").should be_true
    gate.guarded?("/gate-mcp/extra").should be_false
    gate.guarded?("/gate-v1/anything").should be_true
    gate.guarded?("/settings").should be_false
  end

  it "answers the router's and the endpoints' refusals as JSON too" do
    app, gate, _ = gate_app
    client = gate_client(app, gate).as_agent(TOKEN)

    missing = client.get("/gate-v1/nothing-here")
    missing.status_code.should eq 404
    JSON.parse(missing.body)["error"]?.should_not be_nil

    refused = client.post("/gate-v1/approve")
    refused.status_code.should eq 403
    code_of(refused).should eq "humans_only"
  end

  it "names the agent in the audit events of its requests" do
    app, gate, _ = gate_app
    app.config.audit.enabled = true
    events = [] of Azu::Instrumentation::AuditEvent
    app.config.on_audit { |event| events << event }

    person = Azu::Auth::Identity.new("ada")
    delegated = Azu::Auth::Agent.new("agent:9", roles: ["agent"], delegator: person)
    delegating_gate = Azu::Handler::AgentGate.new(paths: ["/gate-v1/"]) { |_token, _context| delegated }
    gate_client(app, delegating_gate).as_agent("anything").post("/gate-v1/act").status_code.should eq 200

    event = events.find! { |entry| entry.path == "/gate-v1/act" }
    event.agent_id.should eq "agent:9"
    event.delegator_id.should eq "ada"
  end

  it "refuses a prefix no token can have" do
    expect_raises(ArgumentError) do
      Azu::Handler::AgentGate.new(paths: ["/gate-mcp"], prefix: "BAD") { |_token, _context| nil }
    end
  end
end
