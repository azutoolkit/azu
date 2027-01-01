require "../../spec_helper"

# What `Access::Requirement#&` and the three layers of route options promise: a caller must meet both sides.
module AccessCombineSpec
  struct Done
    include Azu::Response

    def render
      "done"
    end
  end

  class Plain
    include Azu::Endpoint(Azu::Request, AccessCombineSpec::Done)

    def call : Done
      Done.new
    end
  end

  class ForViewers
    include Azu::Endpoint(Azu::Request, AccessCombineSpec::Done)

    require_role :viewer

    def call : Done
      Done.new
    end
  end

  class ForAdmins
    include Azu::Endpoint(Azu::Request, AccessCombineSpec::Done)

    require_role :admin

    def call : Done
      Done.new
    end
  end

  class Twice
    include Azu::Endpoint(Azu::Request, AccessCombineSpec::Done)

    require_role :admin
    require_role :viewer

    def call : Done
      Done.new
    end
  end

  class Inheriting < ForAdmins
    require_role :viewer
  end

  ROLES = ["viewer", "operator", "admin"]

  def self.user(roles : String = "", permissions = [] of String, provider : String? = nil, amr = [] of String, acr : String? = nil)
    Azu::Auth::Identity.new("u", roles: roles.split, permissions: permissions, amr: amr, acr: acr,
      mfa_verified: !amr.empty? || !acr.nil?, auth_provider: provider)
  end

  def self.app(&) : Azu::App
    app = Azu::App.new
    app.config.auth.bearer({
      "viewer" => user("viewer"),
      "admin"  => user("admin"),
    })
    app.config.auth.roles = ROLES
    yield app
    app
  end

  def self.status(app : Azu::App, path : String, token : String?) : Int32
    headers = HTTP::Headers.new
    headers["Authorization"] = "Bearer #{token}" if token
    response = HTTP::Server::Response.new(IO::Memory.new)
    app.dispatcher(app.default_handlers).call(HTTP::Server::Context.new(HTTP::Request.new("GET", path, headers), response))
    response.status_code
  end
end

describe "Azu::Access::Requirement#&" do
  it "asks for the roles of both sides, in either order" do
    admin, viewer = Azu::Access.role(:admin), Azu::Access.role(:viewer)
    [admin & viewer, viewer & admin].each do |both|
      both.satisfied_by?(AccessCombineSpec.user("viewer"), AccessCombineSpec::ROLES).should be_false
      both.satisfied_by?(AccessCombineSpec.user("operator"), AccessCombineSpec::ROLES).should be_false
      both.satisfied_by?(AccessCombineSpec.user("admin"), AccessCombineSpec::ROLES).should be_true
    end
  end

  it "asks for a role of each side when there is no order of roles" do
    both = Azu::Access.role(:editor, :owner) & Azu::Access.role(:billing)
    both.satisfied_by?(AccessCombineSpec.user("billing")).should be_false
    both.satisfied_by?(AccessCombineSpec.user("editor owner")).should be_false
    both.satisfied_by?(AccessCombineSpec.user("owner billing")).should be_true
  end

  it "asks for one permission of each any_permission list" do
    both = Azu::Access.any_permission(:read, :write) & Azu::Access.any_permission(:export)
    both.satisfied_by?(AccessCombineSpec.user(permissions: ["export"])).should be_false
    both.satisfied_by?(AccessCombineSpec.user(permissions: ["read", "write"])).should be_false
    both.satisfied_by?(AccessCombineSpec.user(permissions: ["write", "export"])).should be_true
  end

  it "asks for a provider that both lists have" do
    both = Azu::Access.social(:google, :github) & Azu::Access.social(:github, :gitlab)
    both.satisfied_by?(AccessCombineSpec.user(provider: "google", amr: ["social"])).should be_false
    both.satisfied_by?(AccessCombineSpec.user(provider: "gitlab", amr: ["social"])).should be_false
    both.satisfied_by?(AccessCombineSpec.user(provider: "github", amr: ["social"])).should be_true
  end

  it "asks for a method of each amr list" do
    both = Azu::Access.mfa(:hwk) & Azu::Access.mfa(:otp, :sms)
    both.satisfied_by?(AccessCombineSpec.user(amr: ["sms"])).should be_false
    both.satisfied_by?(AccessCombineSpec.user(amr: ["hwk"])).should be_false
    both.satisfied_by?(AccessCombineSpec.user(amr: ["hwk", "otp"])).should be_true
  end

  it "refuses two different acr values, which no caller can have" do
    expect_raises(ArgumentError, /acr.*aal3.*aal1/) { Azu::Access.mfa(acr: "aal3") & Azu::Access.mfa(acr: "aal1") }
    same = Azu::Access.mfa(acr: "AAL2") & Azu::Access.mfa(acr: "aal2")
    same.satisfied_by?(AccessCombineSpec.user(acr: "aal2")).should be_true
  end

  it "keeps a rule combined with itself, or with one of another kind, as it was" do
    rule = Azu::Access.role(:operator)
    (rule & rule).should eq rule
    (rule & Azu::Access.authenticated).should eq rule
    (Azu::Access.authenticated & rule).should eq rule
  end

  it "says both in the summary" do
    (Azu::Access.role(:editor, :owner) & Azu::Access.role(:billing)).summary
      .should eq "role in `editor`, `owner` and role `billing`"
    (Azu::Access.any_permission(:read, :write) & Azu::Access.any_permission(:export)).summary
      .should eq "any permission of `read`, `write` and any permission of `export`"
  end
end

describe "Access rules of a scope, an endpoint and a route" do
  it "a route cannot loosen the role of its scope" do
    app = AccessCombineSpec.app do |built|
      built.routes do
        scope "/admin", role: :admin do
          get "/plain", AccessCombineSpec::Plain.new
          get "/endpoint", AccessCombineSpec::ForViewers.new
          get "/route", AccessCombineSpec::Plain.new, role: :viewer
          get "/open", AccessCombineSpec::Plain.new, public: true
        end
      end
    end

    {"/admin/plain", "/admin/endpoint", "/admin/route"}.each do |path|
      {path, AccessCombineSpec.status(app, path, "viewer")}.should eq({path, 403})
      {path, AccessCombineSpec.status(app, path, "admin")}.should eq({path, 200})
    end
    AccessCombineSpec.status(app, "/admin/open", nil).should eq 200
  end

  it "a route can tighten it" do
    app = AccessCombineSpec.app do |built|
      built.routes do
        scope "/v1", role: :viewer do
          get "/endpoint", AccessCombineSpec::ForAdmins.new
        end
      end
    end

    AccessCombineSpec.status(app, "/v1/endpoint", "viewer").should eq 403
    AccessCombineSpec.status(app, "/v1/endpoint", "admin").should eq 200
  end

  it "every require_role of an endpoint and of its parents counts" do
    app = AccessCombineSpec.app do |built|
      built.router.get "/twice", AccessCombineSpec::Twice.new
      built.router.get "/inheriting", AccessCombineSpec::Inheriting.new
    end

    {"/twice", "/inheriting"}.each do |path|
      {path, AccessCombineSpec.status(app, path, "viewer")}.should eq({path, 403})
      {path, AccessCombineSpec.status(app, path, "admin")}.should eq({path, 200})
    end
  end

  it "the OpenAPI document names the role that is needed, whichever layer set it" do
    app = AccessCombineSpec.app do |built|
      built.routes do
        scope "/admin", role: :admin do
          get "/endpoint", AccessCombineSpec::ForViewers.new
        end
        scope "/v1", role: :viewer do
          get "/endpoint", AccessCombineSpec::ForAdmins.new
        end
      end
    end

    paths = JSON.parse(Azu::OpenAPI.document(app, Azu::OpenAPI::Info.new("Spec", "1")).to_json)["paths"]
    {"/admin/endpoint", "/v1/endpoint"}.each do |path|
      {path, paths[path]["get"]["x-required-role"]?}.should eq({path, "admin"})
    end
  end

  it "the OpenAPI document keeps lists apart when an entry of each is needed" do
    app = AccessCombineSpec.app do |built|
      built.config.auth.roles = [] of String
      built.routes do
        scope "/v1", any_permission: [:read, :write], role: :editor do
          get "/one", AccessCombineSpec::Plain.new
          get "/two", AccessCombineSpec::Plain.new, any_permission: [:export], role: :billing
        end
      end
    end

    paths = JSON.parse(Azu::OpenAPI.document(app, Azu::OpenAPI::Info.new("Spec", "1")).to_json)["paths"]
    paths["/v1/one"]["get"]["x-required-any-permissions"].should eq ["read", "write"]
    paths["/v1/one"]["get"]["x-required-roles"]?.should be_nil
    paths["/v1/two"]["get"]["x-required-any-permissions"].should eq [["read", "write"], ["export"]]
    paths["/v1/two"]["get"]["x-required-roles"].should eq ["editor", "billing"]
  end

  it "a rule after public: true starts over, and two acr values raise where the route is declared" do
    app = AccessCombineSpec.app do |built|
      built.routes do
        scope "/admin", role: :admin do
          scope "/shared", public: true do
            get "/members", AccessCombineSpec::Plain.new, role: :viewer
          end
        end
      end
    end
    AccessCombineSpec.status(app, "/admin/shared/members", nil).should eq 401
    AccessCombineSpec.status(app, "/admin/shared/members", "viewer").should eq 200

    expect_raises(ArgumentError, /acr/) do
      AccessCombineSpec.app do |built|
        built.routes do
          scope "/high", acr: "aal3" do
            get "/low", AccessCombineSpec::Plain.new, acr: "aal1"
          end
        end
      end
    end
  end
end
