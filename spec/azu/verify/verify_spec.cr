require "../../spec_helper"
require "../../../src/azu/runs/runs"
require "../../../src/azu/mcp/mcp"
require "../../../src/azu/verify/verify"

module VerifySpec
  struct Done
    include Azu::Response

    def render
      "ok"
    end
  end

  class Step
    def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : Bool
      true
    end
  end

  struct AdminEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    require_role :admin

    def call : Done
      Done.new
    end
  end

  struct AdminAndViewerEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    require_role :admin
    require_role :viewer

    def call : Done
      Done.new
    end
  end

  struct AdminMfaEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    require_role :admin
    require_mfa!

    def call : Done
      Done.new
    end
  end

  struct OwnerEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    require_role :owner

    def call : Done
      Done.new
    end
  end

  struct EditorEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    require_role :editor

    def call : Done
      Done.new
    end
  end

  struct AgentWriteEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    agents_allowed!

    def call : Done
      Done.new
    end
  end

  struct DelegatedWriteEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    require_delegation :posts_write

    def call : Done
      Done.new
    end
  end

  struct ToolEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    mcp_tool "write_tool"

    def call : Done
      Done.new
    end
  end

  struct DelegatedToolEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    mcp_tool "delegated_tool"
    require_delegation :posts_write

    def call : Done
      Done.new
    end
  end

  struct HumanToolEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    humans_only!

    def call : Done
      Done.new
    end
  end

  @[Azu::Verify::Exempt("access.agent_writes", because: "agents here work for the organization, not a person")]
  struct ExemptToolEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    mcp_tool "exempt_tool"

    def call : Done
      Done.new
    end
  end

  struct HookEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    public!
    csrf_exempt!

    def call : Done
      Done.new
    end
  end

  def self.app : Azu::App
    app = Azu::App.new
    app.config.auth.enabled = true
    app.config.auth.role_hierarchy(:viewer, :editor, :admin, :owner)
    app.routes do
      get "/admin", AdminEndpoint
      get "/admin/mfa", AdminMfaEndpoint
      get "/owner", OwnerEndpoint
      get "/editor", EditorEndpoint
      post "/agent", AgentWriteEndpoint
      get "/agent", AgentWriteEndpoint
      post "/delegated", DelegatedWriteEndpoint
      post "/tool", ToolEndpoint
      post "/delegated-tool", DelegatedToolEndpoint
      post "/human", HumanToolEndpoint
      post "/exempt", ExemptToolEndpoint
      post "/hook", HookEndpoint
    end
    app
  end

  struct PlainEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)

    def call : Done
      Done.new
    end
  end

  struct SuperAdminEndpoint
    include Azu::Endpoint(Azu::BareRequest, Done)
    require_role :super_admin

    def call : Done
      Done.new
    end
  end

  # An app to mount: its own hierarchy, where any write needs `admin` unless the route says otherwise.
  def self.api : Azu::App
    api = Azu::App.new
    api.config.auth.enabled = true
    api.config.auth.role_hierarchy(:member, :admin, :super_admin)
    api.routes do
      get "/members", PlainEndpoint
      post "/members", PlainEndpoint
      get "/audit", SuperAdminEndpoint
      get "/admin/mfa", AdminMfaEndpoint
      post "/hook", HookEndpoint
    end
    api
  end

  def self.mount(child : Azu::App, at path : String, into app : Azu::App = self.app) : Azu::App
    app.routes { mount child, at: path }
    app
  end

  def self.found(check : String, app = self.app, config = Azu::Verify::Configuration.new) : Array(String)
    Azu::Verify.findings(app, config).select(&.check.==(check)).map(&.subject)
  end

  def self.definition(name : String, &) : JoobQPro::Workflows::Definition
    builder = JoobQPro::Workflows::WorkflowBuilder.new(name, 1, nil)
    with builder yield
    builder.finish.definition
  end

  def self.definition(name : String, timeout : Time::Span, &) : JoobQPro::Workflows::Definition
    builder = JoobQPro::Workflows::WorkflowBuilder.new(name, 1, timeout)
    with builder yield
    builder.finish.definition
  end

  def self.checks(definitions : Array(JoobQPro::Workflows::Definition), check : String) : Array(String)
    Azu::Verify::Workflows.findings(definitions).select(&.check.==(check)).map(&.subject)
  end
end

# Declared while the files load, before any example: once a spec has given azu/runs a client, `define` registers the
# run with it, over Redis.
Azu::Runs.define("verify-declared") do
  step :check, VerifySpec::Step
  continue_as_new
end

describe Azu::Verify do
  describe "access.admin_mfa" do
    it "finds a route that needs a privileged role and not MFA, and a role above it" do
      VerifySpec.found("access.admin_mfa").sort.should eq ["GET /admin", "GET /owner"]
    end

    it "finds a privileged role that another required role follows" do
      app = Azu::App.new
      app.config.auth.enabled = true
      app.routes { get "/both", VerifySpec::AdminAndViewerEndpoint }
      VerifySpec.found("access.admin_mfa", app).should eq ["GET /both"]
    end

    it "follows the privileged roles of the configuration" do
      config = Azu::Verify::Configuration.new
      config.privileged_roles = ["owner"]
      VerifySpec.found("access.admin_mfa", config: config).should eq ["GET /owner"]
    end

    it "reads the routes of a mounted app with that app's role defaults and hierarchy" do
      app = VerifySpec.mount(VerifySpec.api, at: "/api/v1")
      VerifySpec.found("access.admin_mfa", app).sort.should eq [
        "GET /admin", "GET /api/v1/audit", "GET /owner", "POST /api/v1/members",
      ]
    end

    it "does not apply the role defaults of the outer app to a mounted app" do
      outer = Azu::App.new
      outer.config.auth.default_write_role = :admin
      outer.routes { post "/posts", VerifySpec::PlainEndpoint }
      child = Azu::App.new
      child.config.auth.default_write_role = :member
      child.routes { post "/notes", VerifySpec::PlainEndpoint }
      VerifySpec.found("access.admin_mfa", VerifySpec.mount(child, at: "/child", into: outer)).should eq ["POST /posts"]
    end

    it "reads the routes of an app mounted in a mounted app with the innermost app's rules" do
      middle = Azu::App.new
      middle.config.auth.role_hierarchy(:guest, :member)
      middle.routes { post "/notes", VerifySpec::PlainEndpoint }
      VerifySpec.mount(VerifySpec.api, at: "/v1", into: middle)
      app = VerifySpec.mount(middle, at: "/api")
      VerifySpec.found("access.admin_mfa", app).sort.should eq [
        "GET /admin", "GET /api/v1/audit", "GET /owner", "POST /api/v1/members",
      ]
    end
  end

  describe "access.agent_writes" do
    it "finds a write route that invites agents without delegation, and a write tool" do
      VerifySpec.found("access.agent_writes").sort.should eq ["POST /agent", "POST /exempt", "POST /tool"]
    end

    it "lists an annotated endpoint as exempt, with its reason, and it does not fail" do
      finding = Azu::Verify.findings(VerifySpec.app, Azu::Verify::Configuration.new).find!(&.subject.==("POST /exempt"))
      finding.exempt.should eq "agents here work for the organization, not a person"
      finding.failing?.should be_false
    end

    it "reads the agent rules of a mounted app's default access" do
      outer = Azu::App.new
      open = Azu::App.new
      open.config.auth.default_write_access = Azu::Access::Requirement.new(agents: :allowed)
      open.routes { post "/notes", VerifySpec::PlainEndpoint }
      delegated = Azu::App.new
      delegated.config.auth.default_write_access = Azu::Access::Requirement.new(agents: :allowed, delegation: [] of String)
      delegated.routes { post "/notes", VerifySpec::PlainEndpoint }
      VerifySpec.mount(open, at: "/open", into: outer)
      VerifySpec.mount(delegated, at: "/delegated", into: outer)
      VerifySpec.found("access.agent_writes", outer).should eq ["POST /open/notes"]
    end
  end

  describe "access.public_writes" do
    it "finds a public write route that skips CSRF" do
      VerifySpec.found("access.public_writes").should eq ["POST /hook"]
    end

    it "finds one in a mounted app" do
      app = VerifySpec.mount(VerifySpec.api, at: "/api/v1")
      VerifySpec.found("access.public_writes", app).sort.should eq ["POST /api/v1/hook", "POST /hook"]
    end
  end

  it "runs a rule of the configuration on every route, its findings errors" do
    config = Azu::Verify::Configuration.new
    config.rule("app.no_deletes_under_admin") { |route| "no" if route.pattern.starts_with?("/admin/") }
    found = Azu::Verify.findings(VerifySpec.app, config).select(&.check.==("app.no_deletes_under_admin"))
    found.map(&.subject).should eq ["GET /admin/mfa"]
    found.first.severity.error?.should be_true
  end

  it "mutes a check for a subject with Verify.exempt, matching *" do
    config = Azu::Verify::Configuration.new
    config.exempt("access.admin_mfa", "GET /ad*", because: "behind the VPN")
    findings = Azu::Verify.findings(VerifySpec.app, config).select(&.check.==("access.admin_mfa"))
    findings.find!(&.subject.==("GET /admin")).exempt.should eq "behind the VPN"
    findings.find!(&.subject.==("GET /owner")).exempt.should be_nil
  end

  it "refuses an exemption without a reason" do
    expect_raises(ArgumentError) { Azu::Verify::Configuration.new.exempt("runs.ends", "x", because: " ") }
  end

  it "prints the marker and a document azu verify reads" do
    io = IO::Memory.new
    Azu::Verify.print(io, VerifySpec.app)
    line = io.to_s
    line.should start_with Azu::Verify::MARKER
    document = JSON.parse(line.lchop(Azu::Verify::MARKER))
    document["v"].should eq 1
    document["ok"].should eq false
    first = document["findings"].as_a.first
    first["severity"].as_s.should match /\A(error|warning)\z/
    first["check"].as_s.should_not be_empty
  end

  describe "runs.ends" do
    it "finds continue_as_new with no condition and no limit" do
      endless = VerifySpec.definition("verify-endless") do
        step :check, VerifySpec::Step
        continue_as_new
      end
      bounded = VerifySpec.definition("verify-bounded") do
        step :check, VerifySpec::Step
        continue_as_new only_if: output(:check)
      end
      VerifySpec.checks([endless, bounded], "runs.ends").should eq ["verify-endless"]
    end

    it "finds runs that start each other as children, unconditionally" do
      a = VerifySpec.definition("verify-a") { child :b, "verify-b" }
      b = VerifySpec.definition("verify-b") { child :a, "verify-a" }
      c = VerifySpec.definition("verify-c") do
        step :check, VerifySpec::Step
        child :again, "verify-c", only_if: output(:check)
      end
      VerifySpec.checks([a, b, c], "runs.ends").sort.should eq ["verify-a", "verify-b"]
    end
  end

  describe "runs.waits" do
    it "finds a wait and an approval with no timeout in a run with none" do
      waiting = VerifySpec.definition("verify-waits") do
        wait_for :paid, signal: "paid"
        wait_for :shipped, signal: "shipped", timeout: 1.hour
        approval :ship
      end
      bounded = VerifySpec.definition("verify-waits-bounded", 1.day) do
        wait_for :paid, signal: "paid"
      end
      VerifySpec.checks([waiting, bounded], "runs.waits").should eq ["verify-waits/paid", "verify-waits/ship"]
      Azu::Verify::Workflows.findings([waiting]).find!(&.subject.==("verify-waits/ship")).message.should contain "approval :ship"
    end
  end

  describe "runs.compensation" do
    it "finds a step with effects and no compensate before a later step, once the run compensates any" do
      order = VerifySpec.definition("verify-order") do
        step :reserve, VerifySpec::Step, compensate: compensation(VerifySpec::Step)
        step :email, VerifySpec::Step
        approval :ship, timeout: 1.hour
        step :charge, VerifySpec::Step, compensate: compensation(VerifySpec::Step)
        step :receipt, VerifySpec::Step
      end
      plain = VerifySpec.definition("verify-plain") do
        step :one, VerifySpec::Step
        step :two, VerifySpec::Step
      end
      VerifySpec.checks([order, plain], "runs.compensation").should eq ["verify-order/email"]
    end
  end

  it "reads the runs this process declared" do
    Azu::Verify.findings(Azu::App.new, Azu::Verify::Configuration.new).map(&.subject).should contain "verify-declared"
  end
end
