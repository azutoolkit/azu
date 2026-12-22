require "../../spec_helper"
require "../../../src/azu/inertia"
require "../../../src/azu/inertia/testing"
require "file_utils"

module InertiaSpec
  struct Props
    include JSON::Serializable

    getter users : Array(String)
    getter title : String

    def initialize(@users : Array(String), @title : String)
    end
  end

  struct Index
    include Azu::Endpoint(Azu::Request, Azu::Inertia::Response(Props))

    def call : Azu::Inertia::Response(Props)
      Azu::Inertia.render "Users/Index", Props.new(["ada", %(<b>"x"</b>)], "Users")
    end
  end

  struct CreateRequest
    include Azu::Request

    getter name : String = ""

    validate name, presence: true, message: "must be present"

    def initialize(@name = "")
    end
  end

  struct Create
    include Azu::Endpoint(CreateRequest, Azu::Response::Empty)

    def call : Azu::Response::Empty
      redirect to: "/users", status: 302
    end
  end

  struct Away
    include Azu::Routable

    def call(context : HTTP::Server::Context)
      Azu::Inertia.location(context, "https://example.org/out")
    end
  end

  def self.app(dir : String) : Azu::App
    app = Azu::App.new
    app.config.env = Azu::Environment::Test
    app.config.templates.path = dir
    app.config.inertia.version = "v1"
    app.config.inertia.secret = "0123456789abcdef0123456789abcdef"
    app.config.inertia.share { |context| {app: "blog", title: "shared", path: context.request.path} }
    app.routes do
      get "/users", Index
      post "/users", Create
      put "/users", Create
      get "/away", Away
    end
    app
  end

  def self.client(&)
    dir = File.tempname("azu-inertia")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "app.jinja"), "<html><body>{{ inertia_root }}</body></html>")
    app = app(dir)
    handlers = [Azu::Handler::Rescuer.new, Azu::Inertia::Handler.new] of HTTP::Handler
    yield Azu::Testing::Client.new(app, handlers), app, dir
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end

describe Azu::Inertia do
  it "answers a first visit with the root template and the page in data-page" do
    InertiaSpec.client do |client|
      response = client.get("/users?page=2")
      response.status_code.should eq 200
      response.headers["Content-Type"].should start_with("text/html")
      response.headers["Vary"].should contain("X-Inertia")
      response.headers["X-Inertia"]?.should be_nil
      response.body.should start_with(%(<html><body><script data-page="app" type="application/json">{"component":))
      response.body.should end_with(%(</script><div id="app"></div></body></html>))
      response.body.should_not contain("<b>")
      response.body.should contain(%(\\u003cb>\\"x\\"\\u003c/b>))

      page = response.inertia
      page.component.should eq "Users/Index"
      page.url.should eq "/users?page=2"
      page.version.should eq "v1"
      page.props["users"].as_a.map(&.as_s).should eq ["ada", %(<b>"x"</b>)]
    end
  end

  it "puts the page in the root element's data-page for the clients before Inertia 3" do
    InertiaSpec.client do |client, app|
      app.config.inertia.initial_page = Azu::Inertia::InitialPage::Attribute
      response = client.get("/users")
      response.body.should start_with(%(<html><body><div id="app" data-page="{&quot;component&quot;))
      response.body.should_not contain(%(<b>"x"</b>))
      response.inertia.props["users"].as_a.map(&.as_s).should eq ["ada", %(<b>"x"</b>)]
    end
  end

  it "gives the root template the variables of config.inertia.template_data, escaped" do
    InertiaSpec.client do |client, app, dir|
      File.write(File.join(dir, "app.jinja"), %(<meta name="t" content="{{ token }}">{{ inertia_root }}))
      app.config.inertia.template_data { |context| {"token" => %(#{context.request.path}"><x>)} }
      body = client.get("/users").body
      body.should start_with(%(<meta name="t" content="/users&quot;&gt;&lt;x&gt;"><script data-page="app"))
      client.get("/users", headers: Azu::Inertia.headers("v1")).body.should_not contain("meta")
    end
  end

  it "answers the Inertia client with the page object" do
    InertiaSpec.client do |client|
      response = client.get("/users", headers: Azu::Inertia.headers("v1"))
      response.headers["X-Inertia"].should eq "true"
      response.headers["Content-Type"].should start_with("application/json")
      response.headers.get("Vary").join(",").scan("X-Inertia").size.should eq 1
      page = response.inertia
      page.component.should eq "Users/Index"
      page.props["errors"].as_h.should be_empty
    end
  end

  it "merges shared props under the page's own" do
    InertiaSpec.client do |client|
      props = client.get("/users", headers: Azu::Inertia.headers("v1")).inertia.props
      props["app"].should eq "blog"
      props["path"].should eq "/users"
      props["title"].should eq "Users"
    end
  end

  it "returns only the props a partial reload asks for, when it names this component" do
    InertiaSpec.client do |client|
      headers = Azu::Inertia.headers("v1")
      headers["X-Inertia-Partial-Component"] = "Users/Index"
      headers["X-Inertia-Partial-Data"] = "users"
      client.get("/users", headers: headers).inertia.props.as_h.keys.sort!.should eq ["errors", "users"]

      headers.delete("X-Inertia-Partial-Data")
      headers["X-Inertia-Partial-Except"] = "users, app"
      client.get("/users", headers: headers).inertia.props.as_h.keys.sort!.should eq ["errors", "path", "title"]

      headers["X-Inertia-Partial-Component"] = "Other/Page"
      client.get("/users", headers: headers).inertia.props.as_h.has_key?("users").should be_true
    end
  end

  it "sends a client built from other assets to a full page load" do
    InertiaSpec.client do |client|
      response = client.get("/users?page=3", headers: Azu::Inertia.headers("old"))
      response.status_code.should eq 409
      response.headers["X-Inertia-Location"].should eq "/users?page=3"
      response.body.should be_empty

      client.post("/users", headers: Azu::Inertia.headers("old"), form: {"name" => "ada"}).status_code.should eq 302
    end
  end

  it "turns a 302 after PUT into 303, and leaves POST alone" do
    InertiaSpec.client do |client|
      client.put("/users", headers: Azu::Inertia.headers("v1"), form: {"name" => "ada"}).status_code.should eq 303
      client.post("/users", headers: Azu::Inertia.headers("v1"), form: {"name" => "ada"}).status_code.should eq 302
      client.put("/users", form: {"name" => "ada"}).status_code.should eq 302
    end
  end

  it "sends a refused request back with its errors, which the next page gets once" do
    InertiaSpec.client do |client|
      headers = Azu::Inertia.headers("v1")
      headers["Referer"] = "http://localhost/users?page=2"
      headers["Host"] = "localhost"
      response = client.post("/users", headers: headers, form: {"name" => ""})
      response.status_code.should eq 303
      response.headers["Location"].should eq "/users?page=2"

      props = client.get("/users", headers: Azu::Inertia.headers("v1")).inertia.props
      props["errors"]["name"].should eq "must be present"
      client.get("/users", headers: Azu::Inertia.headers("v1")).inertia.props["errors"].as_h.should be_empty
    end
  end

  it "puts the errors under the error bag the client names" do
    InertiaSpec.client do |client|
      headers = Azu::Inertia.headers("v1")
      headers["X-Inertia-Error-Bag"] = "createUser"
      client.post("/users", headers: headers, form: {"name" => ""}).headers["Location"].should eq "/"
      client.get("/users").inertia.props["errors"]["createUser"]["name"].should eq "must be present"
    end
  end

  it "answers a refused request that is not Inertia's as before" do
    InertiaSpec.client do |client|
      client.post("/users", form: {"name" => ""}).status_code.should eq 422
    end
  end

  it "ignores an errors cookie it did not sign, or one that is past its minute" do
    InertiaSpec.client do |client, app|
      forged = Base64.urlsafe_encode(%(#{Time.utc.to_unix + 60}:{"name":"forged"}), padding: false)
      headers = Azu::Inertia.headers("v1")
      headers["Cookie"] = "azu_inertia_errors=#{forged}.#{"0" * 64}"
      client.get("/users", headers: headers).inertia.props["errors"].as_h.should be_empty

      payload = Base64.urlsafe_encode(%(#{Time.utc.to_unix - 5}:{"name":"late"}), padding: false)
      signature = OpenSSL::HMAC.hexdigest(:sha256, app.config.inertia.secret, "azu-inertia-errors:#{payload}")
      headers["Cookie"] = "azu_inertia_errors=#{payload}.#{signature}"
      client.get("/users", headers: headers).inertia.props["errors"].as_h.should be_empty

      fresh = Base64.urlsafe_encode(%(#{Time.utc.to_unix + 30}:{"name":"fresh"}), padding: false)
      signature = OpenSSL::HMAC.hexdigest(:sha256, app.config.inertia.secret, "azu-inertia-errors:#{fresh}")
      headers["Cookie"] = "azu_inertia_errors=#{fresh}.#{signature}"
      client.get("/users", headers: headers).inertia.props["errors"]["name"].should eq "fresh"
    end
  end

  it "only sends a refused request back to a page of this site" do
    request = HTTP::Request.new("POST", "/users", HTTP::Headers{"Host" => "app.test", "Referer" => "https://app.test/a/b?c=1#frag"})
    Azu::Inertia::Handler.back(request).should eq "/a/b?c=1"
    ["https://evil.test/x", "https://app.test.evil.test/x", "/relative", "javascript:alert(1)", "http://[bad"].each do |referer|
      request.headers["Referer"] = referer
      Azu::Inertia::Handler.back(request).should eq "/"
    end
  end

  it "makes the browser leave for a location outside the app" do
    InertiaSpec.client do |client|
      inside = client.get("/away", headers: Azu::Inertia.headers("v1"))
      inside.status_code.should eq 409
      inside.headers["X-Inertia-Location"].should eq "https://example.org/out"
      outside = client.get("/away")
      outside.status_code.should eq 302
      outside.headers["Location"].should eq "https://example.org/out"
    end
  end

  it "takes the version from the build manifest when none is set" do
    dir = File.tempname("azu-inertia-version")
    Dir.mkdir_p(dir)
    config = Azu::Inertia::Configuration.new
    config.manifest_path = File.join(dir, "manifest.json")
    config.version.should eq ""
    File.write(config.manifest_path, "{}")
    first = config.version
    first.size.should eq 40
    File.write(config.manifest_path, %({"a":1}))
    File.touch(config.manifest_path, Time.utc + 5.seconds)
    config.version.should_not eq first
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "refuses props and shared props that are not objects" do
    config = Azu::Inertia::Configuration.new
    context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/"), HTTP::Server::Response.new(IO::Memory.new))
    expect_raises(ArgumentError, /must be a JSON object/) { Azu::Inertia::Page.build(context, config, "X", [1]) }
    config.share { |_context| [1] }
    expect_raises(ArgumentError, /must return a JSON object/) { config.shared(context) }
  end
end
