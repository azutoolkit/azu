require "../../spec_helper"
require "../../../src/azu/dev/dev"
require "../../../src/azu/testing"

module RestClientSpecShop
  struct Address
    include JSON::Serializable
    getter street : String
    getter zip : String?

    def initialize(@street, @zip = nil)
    end
  end

  struct Order
    include Azu::Request
    getter id : Int64 = 0_i64
    getter email : String = ""
    getter quantity : Int32 = 1
    getter state : String = "open"
    getter code : String = ""
    getter note : String?
    getter tags : Array(String) = [] of String
    validate email, presence: true, match: /@/
    validate quantity, gte: 3
    validate state, in: ["shipped", "open"]
    validate code, presence: true, size: 12..14
  end

  struct Whose
    include Azu::Response

    def initialize(@text : String)
    end

    def render
      @text
    end
  end

  struct UpdateEndpoint
    include Azu::Endpoint(Order, Whose)

    def call : Whose
      person = context.principal
      Whose.new("#{person.try(&.id)} #{person.try(&.roles.to_a)} #{person.try(&.scopes.to_a)}")
    end
  end

  struct Search
    include Azu::Request
    getter email : String?
    getter page : Int32 = 1
  end

  struct ListEndpoint
    include Azu::Endpoint(Search, Whose)

    def call : Whose
      Whose.new(context.principal.try(&.id) || "nobody")
    end
  end
end

private def app : Azu::Configuration
  Azu::Configuration.new.tap do |config|
    config.env = Azu::Environment::Development
    config.auth.enabled = true
    config.auth.roles = [:guest, :clerk, :boss]
    config.router.put "/orders/:id", RestClientSpecShop::UpdateEndpoint, requires: Azu::Access.role("clerk", "boss") & Azu::Access.permissions("orders:write") & Azu::Access.mfa
    config.router.get "/orders", RestClientSpecShop::ListEndpoint, public: true
    config.router.get "/things/:uuid/files/*path", RestClientSpecShop::ListEndpoint, public: true
    config.install_preset_hooks!
  end
end

private SIGNED = {"Host" => "localhost:4000", "X-Requested-With" => "azu-dashboard", "Content-Type" => "application/json"}

private def send(config : Azu::Configuration, method : String, path : String, person : String?, body : String? = nil, headers = SIGNED, remote = "127.0.0.1") : HTTP::Client::Response
  io = IO::Memory.new
  all = HTTP::Headers.new
  headers.each { |name, value| all[name] = value }
  person.try { |text| all[Azu::Dev::SignIn::HEADER] = text }
  request = HTTP::Request.new(method, path, all, body)
  request.remote_address = Socket::IPAddress.new(remote, 50_000)
  response = HTTP::Server::Response.new(io)
  Azu.with_config(config) do
    dashboard = Azu::Handler::DevDashboard.new
    dashboard.next = ->(context : HTTP::Server::Context) do
      config.router.process(context)
      nil
  rescue ex : Azu::Response::Error
    context.response.status = ex.status
    end
    dashboard.call(HTTP::Server::Context.new(request, response))
  end
  response.close
  HTTP::Client::Response.from_io(IO::Memory.new(io.to_s))
end

describe Azu::Dev::Example do
  it "makes a request the contract accepts, and one it refuses" do
    example = Azu::Dev::Example.for("PUT", "/orders/:id", app) || raise "no example"
    example.variants.map(&.name).should eq ["All fields", "Required fields only", "Without the required fields"]
    first = example.variants.first
    first.params["id"].to_i64.should eq 1
    first.query.should eq ""
    body = JSON.parse(first.body)
    body["id"]?.should be_nil
    order = RestClientSpecShop::Order.from_json(first.body)
    order.valid?.should be_true, order.errors.map(&.message).to_s
    example.roles.should eq ["clerk"]
    example.scopes.should eq ["orders:write"]
    example.mfa?.should be_true
  end

  it "signs in with a role and a scope of every rule that must hold" do
    config = Azu::Configuration.new
    config.auth.enabled = true
    config.router.get "/orders", RestClientSpecShop::ListEndpoint, requires: Azu::Access.role(:clerk, :boss) & Azu::Access.role(:staff) &
                                                                             Azu::Access.any_permission(:a, :b) & Azu::Access.any_permission(:c)
    example = Azu::Dev::Example.for("GET", "/orders", config) || raise "no example"
    example.roles.should eq ["clerk", "staff"]
    example.scopes.should eq ["a", "c"]
  end

  it "puts the fields of a GET in the query, and gives every part of the path a value" do
    list = Azu::Dev::Example.for("GET", "/orders", app) || raise "no example"
    list.variants.first.body.should eq ""
    list.variants.first.query.lines.should contain "email=ada@example.com"
    list.roles.should be_empty
    glob = Azu::Dev::Example.for("GET", "/things/:uuid/files/*path", app) || raise "no example"
    glob.variants.first.params.should eq({"uuid" => Azu::Dev::Example::UUID, "path" => "1"})
    Azu::Dev::Example.for("GET", "/nothing", app).should be_nil
  end

  it "is answered to a page of this machine's name only" do
    path = "/dev-dashboard/example.json?method=GET&path=/orders"
    send(app, "GET", path, nil).status_code.should eq 200
    send(app, "GET", path, nil, headers: {"Host" => "evil.test"}).status_code.should eq 403
    send(app, "GET", "/dev-dashboard/example.json?method=GET&path=/nope", nil).status_code.should eq 404
  end
end

describe Azu::Dev::SignIn do
  body = %({"email":"a@b.c","quantity":3,"code":"123456789012"})
  clerk = %({"name":"","roles":["clerk"],"scopes":["orders:write"],"mfa":true})

  it "lets the request in as the person that was picked" do
    send(app, "PUT", "/orders/1", nil, body).status_code.should eq 401
    send(app, "PUT", "/orders/1", %({"name":"ada","roles":["guest"]}), body).status_code.should eq 403
    answer = send(app, "PUT", "/orders/1", clerk, body)
    {answer.status_code, answer.body}.should eq({200, %(developer ["clerk"] ["orders:write"])})
  end

  it "answers this machine's own page in development only" do
    send(app, "PUT", "/orders/1", clerk, body, remote: "10.0.0.5").status_code.should eq 403
    send(app, "PUT", "/orders/1", clerk, body, headers: SIGNED.reject("X-Requested-With")).status_code.should eq 403
    send(app, "PUT", "/orders/1", clerk, body, headers: SIGNED.merge({"Origin" => "http://evil.test"})).status_code.should eq 403
    send(app, "PUT", "/orders/1", clerk, body, headers: SIGNED.merge({"Host" => "evil.test"})).status_code.should eq 403
    production = app.tap { |config| config.env = Azu::Environment::Production }
    send(production, "PUT", "/orders/1", clerk, body).status_code.should eq 401
  end

  it "asks the app's own block when a name is given" do
    asked = [] of String
    Azu::Dev.sign_in do |_, name|
      raise "no such user" if name == "bob"
      asked << name
    end
    send(app, "GET", "/orders", %({"name":"ada"})).body.should eq "ada"
    send(app, "GET", "/orders", "{}").body.should eq "developer"
    asked.should eq ["ada"]
    refused = send(app, "GET", "/orders", %({"name":"bob"}))
    refused.status_code.should eq 403
    refused.body.should contain "no such user"
    send(app, "GET", "/orders", "{").status_code.should eq 403
  ensure
    Azu::Dev::SignIn.block = nil
  end
end
