require "../spec_helper"

private record PolicySpecPost, id : Int32, author_id : String, published : Bool = true

private POSTS = {
  1 => PolicySpecPost.new(1, "ann"),
  2 => PolicySpecPost.new(2, "bob"),
  3 => PolicySpecPost.new(3, "bob", published: false),
}

private struct PolicySpecPostPolicy
  include Azu::Policy(PolicySpecPost)

  def show? : Bool
    record.published || owner?
  end

  def update? : Bool
    owner? || role?(:operator)
  end

  def destroy? : Bool
    permission?("posts:destroy")
  end

  private def owner? : Bool
    record.author_id == principal.id
  end
end

# A base of the application's own, generic over the record.
private abstract struct PolicySpecBase(R)
  include Azu::Policy(R)

  def admin? : Bool
    role?(:admin)
  end
end

private struct PolicySpecNotePolicy < PolicySpecBase(String)
  def read? : Bool
    admin? || record == principal.id
  end
end

private module PolicySpecLookups
  class_property count = 0

  def self.find?(id : Int32) : PolicySpecPost?
    self.count += 1
    POSTS[id]?
  end
end

private struct PolicySpecResponse
  include Azu::Response

  def initialize(@body : String)
  end

  def render
    @body
  end
end

private struct PolicySpecShow
  include Azu::Endpoint(Azu::Request, PolicySpecResponse)

  def call : PolicySpecResponse
    post = authorize POSTS[params["id"].to_i], PolicySpecPostPolicy, :show?, hide: true
    PolicySpecResponse.new("post #{post.id} edit=#{allowed?(post, PolicySpecPostPolicy, :update?)}")
  end
end

private struct PolicySpecUpdate
  include Azu::Endpoint(Azu::Request, PolicySpecResponse)

  def call : PolicySpecResponse
    post = authorize POSTS[params["id"].to_i], PolicySpecPostPolicy, :update?
    PolicySpecResponse.new("updated #{post.id}")
  end
end

private struct PolicySpecDestroy
  include Azu::Endpoint(Azu::Request, PolicySpecResponse)

  def call : PolicySpecResponse
    authorize POSTS[params["id"].to_i], PolicySpecPostPolicy, :destroy?
    PolicySpecResponse.new("destroyed")
  end
end

private struct PolicySpecFind
  include Azu::Endpoint(Azu::Request, PolicySpecResponse)

  def call : PolicySpecResponse
    post = authorize PolicySpecLookups.find?(params["id"].to_i), PolicySpecPostPolicy, :update?
    PolicySpecResponse.new("found #{post.id}") # post is not nilable here
  end
end

private struct PolicySpecNote
  include Azu::Endpoint(Azu::Request, PolicySpecResponse)

  def call : PolicySpecResponse
    PolicySpecResponse.new("note #{authorize params["owner"], PolicySpecNotePolicy, :read?}")
  end
end

private struct PolicySpecPublicFind
  include Azu::Endpoint(Azu::Request, PolicySpecResponse)

  def call : PolicySpecResponse
    post = authorize PolicySpecLookups.find?(params["id"].to_i), PolicySpecPostPolicy, :show?, hide: true
    PolicySpecResponse.new("found #{post.id} #{allowed? PolicySpecLookups.find?(99), PolicySpecPostPolicy, :show?}")
  end
end

# Public: nobody has to be signed in to reach `call`.
private struct PolicySpecPeek
  include Azu::Endpoint(Azu::Request, PolicySpecResponse)

  def call : PolicySpecResponse
    PolicySpecResponse.new("edit=#{allowed?(POSTS[1], PolicySpecPostPolicy, :update?)}")
  end
end

private struct PolicySpecPublicUpdate
  include Azu::Endpoint(Azu::Request, PolicySpecResponse)

  def call : PolicySpecResponse
    authorize POSTS[1], PolicySpecPostPolicy, :update?
    PolicySpecResponse.new("updated")
  end
end

private def policy_app : Azu::App
  app = Azu::App.new
  app.config.error_format = Azu::ErrorFormat::Envelope
  app.config.auth.enabled = true
  app.config.auth.role_hierarchy :viewer, :operator, :admin
  app.config.auth.forbidden_code = "not_yours"
  app.config.auth.authenticator = Azu::Auth::BearerAuthenticator.new({
    "ann"   => Azu::Auth::Identity.new("ann", roles: ["viewer"]),
    "bob"   => Azu::Auth::Identity.new("bob", roles: ["viewer"], permissions: ["posts:destroy"]),
    "admin" => Azu::Auth::Identity.new("root", roles: ["admin"]),
  })
  viewer = Azu::Access.role(:viewer)
  app.router.get "/posts/:id", PolicySpecShow.new
  app.router.put "/posts/:id", PolicySpecUpdate.new, requires: viewer
  app.router.delete "/posts/:id", PolicySpecDestroy.new, requires: viewer
  app.router.get "/find/:id", PolicySpecFind.new
  app.router.get "/notes/:owner", PolicySpecNote.new
  app.router.get "/public/:id", PolicySpecPublicFind.new, public: true
  app.router.get "/peek", PolicySpecPeek.new, public: true
  app.router.put "/peek", PolicySpecPublicUpdate.new, public: true
  app
end

private def policy_call(app : Azu::App, method : String, path : String, token : String? = nil) : {Int32, String}
  headers = HTTP::Headers.new
  headers["Authorization"] = "Bearer #{token}" if token
  io = IO::Memory.new
  response = HTTP::Server::Response.new(io)
  app.dispatcher(app.default_handlers).call(HTTP::Server::Context.new(HTTP::Request.new(method, path, headers), response))
  response.close
  {response.status_code, io.to_s.split("\r\n\r\n", 2).last}
end

# Whether *program* compiles (without generating code), and what the compiler said.
private def compiles?(program : String) : {Bool, String}
  path = File.join(Dir.tempdir, "azu_policy_compile_#{Random::Secure.hex(6)}.cr")
  library = Path[File.expand_path("../../src/azu", __DIR__)].relative_to(Dir.tempdir).to_s
  library = "./#{library}" unless library.starts_with?('.')
  File.write(path, %(require "#{library}"\n#{program}\n))
  output = IO::Memory.new
  status = Process.run("crystal", ["build", "--no-codegen", "--no-color", path], output: output, error: output)
  {status.success?, output.to_s}
ensure
  File.delete(path) if path && File.exists?(path)
end

private POLICY_PROGRAM = <<-CR
  record Note, owner : String

  struct NotePolicy
    include Azu::Policy(Note)

    def update? : Bool
      record.owner == principal.id
    end
  end

  struct NoteEndpoint
    include Azu::Endpoint(Azu::Request, Azu::Response::Empty)

    def call : Azu::Response::Empty
      authorize Note.new("ann"), NotePolicy, %s
      Azu::Response::Empty.new
    end
  end

  NoteEndpoint.new.call # reachable, so the compiler types it
  CR

describe Azu::Policy do
  it "lets the request through when the policy says yes, and answers the record" do
    policy_call(policy_app, "PUT", "/posts/1", "ann").should eq({200, "updated 1"})
  end

  it "refuses with 403 and the configured code when the policy says no" do
    status, body = policy_call(policy_app, "PUT", "/posts/2", "ann")
    status.should eq 403
    JSON.parse(body)["error"]["code"].should eq "not_yours"
  end

  it "reads roles through the hierarchy" do
    policy_call(policy_app, "PUT", "/posts/2", "admin").should eq({200, "updated 2"})
  end

  it "reads permissions" do
    policy_call(policy_app, "DELETE", "/posts/1", "bob").should eq({200, "destroyed"})
    policy_call(policy_app, "DELETE", "/posts/1", "ann")[0].should eq 403
  end

  it "answers 404 instead of 403 with hide: true" do
    policy_call(policy_app, "GET", "/posts/3", "bob")[0].should eq 200
    status, body = policy_call(policy_app, "GET", "/posts/3", "ann")
    status.should eq 404
    JSON.parse(body)["error"]["code"].should eq "not_found"
  end

  it "answers the question itself with allowed?" do
    policy_call(policy_app, "GET", "/posts/1", "ann")[1].should eq "post 1 edit=true"
    policy_call(policy_app, "GET", "/posts/1", "bob")[1].should eq "post 1 edit=false"
  end

  it "says no to allowed? and 401 to authorize when nobody is signed in" do
    policy_call(policy_app, "GET", "/peek").should eq({200, "edit=false"})
    status, body = policy_call(policy_app, "PUT", "/peek")
    status.should eq 401
    JSON.parse(body)["error"]["code"].should eq "unauthorized"
  end

  it "answers 404 for a record that is nil, and hands on one that is not" do
    policy_call(policy_app, "GET", "/find/1", "ann").should eq({200, "found 1"})
    policy_call(policy_app, "GET", "/find/99", "ann")[0].should eq 404
  end

  it "evaluates the record once" do
    PolicySpecLookups.count = 0
    policy_call(policy_app, "GET", "/find/1", "ann")
    PolicySpecLookups.count.should eq 1
  end

  it "refuses an anonymous caller before the record is looked at, so 401 says nothing about it" do
    PolicySpecLookups.count = 0
    policy_call(policy_app, "GET", "/public/1")[0].should eq 401
    policy_call(policy_app, "GET", "/public/99")[0].should eq 401
    PolicySpecLookups.count.should eq 0
  end

  it "works from a generic base policy of the application's own" do
    policy_call(policy_app, "GET", "/notes/ann", "ann").should eq({200, "note ann"})
    policy_call(policy_app, "GET", "/notes/ann", "admin").should eq({200, "note ann"})
    policy_call(policy_app, "GET", "/notes/ann", "bob")[0].should eq 403
  end

  it "does not compile a question the policy does not define, or one that is not a symbol" do
    pending!("needs the crystal compiler on PATH") unless Process.find_executable("crystal")
    compiles?(POLICY_PROGRAM % ":update?")[0].should be_true
    ok, output = compiles?(POLICY_PROGRAM % ":destroy?")
    ok.should be_false
    output.should contain("undefined method 'destroy?'")
    ok, output = compiles?(POLICY_PROGRAM % %("update?"))
    ok.should be_false
    output.should contain("authorize takes the policy's question as a symbol")
  end
end
