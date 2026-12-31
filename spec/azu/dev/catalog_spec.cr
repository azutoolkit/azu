require "../../spec_helper"
require "sqlite3"
require "../../../src/azu/cql"
require "../../../src/azu/dev/dev"
require "../../../src/azu/mail"
require "../../../src/azu/mcp"
require "../../../src/azu/joobq"
require "../../support/integration_helpers"

include IntegrationHelpers

private alias Catalog = Azu::Dev::Catalog
private alias CatalogMap = Azu::Dev::CatalogMap
private alias Line = Azu::Dev::CatalogMap::Line

CatalogSpecDB = Azu::CQL.schema(:catalog_spec, "sqlite3://%3Amemory%3A") do
  table :authors do
    primary :id, Int64
    column :name, String
  end
  table :posts do
    primary :id, Int64
    column :title, String
    column :note, String, null: true
    column :author_id, Int64
    foreign_key :author_id, references: :authors
  end
end

# Declaring a schema gives it to the dashboard, where the specs of the other files expect no database.
Azu::QueryStore.instance.adapter = nil

module CatalogSpecShop
  struct Shown
    include Azu::Response

    def render
      "shown"
    end
  end

  struct Post
    include JSON::Serializable
    getter id : Int64

    def initialize(@id)
    end
  end

  module Posts
    struct NewPost
      include Azu::Request
      getter title : String = ""
      getter tags : Array(String) = [] of String
      getter state : String = "draft"
      getter rating : Int32 = 1
      validate title, presence: true, size: 2..50
      validate state, in: ["draft", "published"]
      validate rating, gte: 1
    end

    struct IndexEndpoint
      include Azu::Endpoint(Azu::Request, Shown)

      def call : Shown
        Shown.new
      end
    end

    struct CreateEndpoint
      include Azu::Endpoint(NewPost, Azu::Response::Json(Post))
      mcp_tool name: "write_post"

      def call : Azu::Response::Json(Post)
        Azu::Response::Json.new(Post.new(1_i64))
      end
    end
  end

  module Users
    # The same class name as the posts' one: only the namespace tells them apart.
    struct IndexEndpoint
      include Azu::Endpoint(Azu::Request, Shown)

      def call : Shown
        Shown.new
      end
    end
  end

  class NewsMailer < Azu::Mailer
    def weekly : Nil
    end
  end

  struct DigestJob
    include JoobQ::Job
    @queue = "catalog_spec"

    def initialize
    end

    def perform
    end
  end
end

private def config : Azu::Configuration
  Azu::Configuration.new.tap do |config|
    config.env = Azu::Environment::Development
    config.router.get "/posts", CatalogSpecShop::Posts::IndexEndpoint, public: true
    config.router.post "/posts", CatalogSpecShop::Posts::CreateEndpoint, requires: Azu::Access.role("editor")
    config.router.get "/users", CatalogSpecShop::Users::IndexEndpoint
  end
end

private def adapter : Azu::DatabaseAdapter
  Azu::CQL::SchemaAdapter.new(CatalogSpecDB)
end

private def map(seen : Azu::Dev::Seen = Azu::Dev::Seen.new, catalog : Catalog = Catalog.new(config, adapter)) : CatalogMap
  CatalogMap.new(catalog, seen)
end

describe Catalog do
  it "describes each endpoint by its contract, its access rule and its tool" do
    catalog = Catalog.new(config, adapter)
    create = catalog.endpoints.find!(&.method.==("POST"))

    create.service.should eq "Posts"
    create.handler.should eq "CatalogSpecShop::Posts::CreateEndpoint"
    create.access.should eq "role editor"
    create.tool.should eq "write_post"
    create.response.should eq "CatalogSpecShop.Post"
    create.fields.map { |field| {field.name, field.type, field.required} }.should contain({"title", "string", true})
    create.fields.map { |field| {field.name, field.type} }.should contain({"tags", "string[]"})
    catalog.schemas.has_key?("CatalogSpecShop.Post").should be_true
    catalog.endpoints.map { |found| {found.id, found.access} }.should eq [
      {"GET /posts", "public"}, {"POST /posts", "role editor"}, {"GET /users", "none declared"},
    ]
  end

  it "gives the rules of a field, and leaves an enum to its type" do
    fields = Catalog.new(config, adapter).endpoints.find!(&.method.==("POST")).fields.to_h { |field| {field.name, field} }

    fields["title"].rules.should eq "minLength 2, maxLength 50"
    fields["rating"].rules.should eq "minimum 1"
    fields["tags"].rules.should be_nil
    fields["state"].rules.should be_nil
    fields["state"].type.should eq %("draft" | "published")
  end

  it "names a service by its namespace, without the application's own" do
    Catalog.services(["Shop::HomeEndpoint", "Shop::Users::Show", "Shop::Admin::Users::Show", "Azu::OpenAPI::Handler"]).should eq({
      "Shop::HomeEndpoint" => "Shop", "Shop::Users::Show" => "Users", "Shop::Admin::Users::Show" => "Admin::Users",
      "Azu::OpenAPI::Handler" => "Azu::OpenAPI",
    })
    Catalog.services(["Home", "Shop::Users::Show"]).should eq({"Home" => "Application", "Shop::Users::Show" => "Shop::Users"})
  end

  it "reads the tables and their keys from the schema, without a query" do
    tables = Catalog.new(config, adapter).tables.not_nil!
    tables.map(&.name).should eq %w[authors posts]
    tables[1].columns.map { |column| {column.name, column.null, column.primary} }.should eq [
      {"id", false, true}, {"title", false, false}, {"note", true, false}, {"author_id", false, false},
    ]
    tables[1].references.map { |key| {key.columns, key.table, key.references} }.should eq [{["author_id"], "authors", ["id"]}]
    Catalog.new(config, nil).tables.should be_nil
  end

  it "takes a section from every module that adds one, and survives one that fails" do
    sections = Azu::Instrumentation.catalog_sections
    Azu::Instrumentation.catalog("spec") { [Azu::Instrumentation::CatalogEntry.new("one", {"kind" => "test"})] }
    Azu::Instrumentation.catalog("broken") { raise "no" }
    found = Catalog.new(config, nil).sections
    found["spec"].map(&.name).should eq ["one"]
    found["broken"].should be_empty
    found["mailers"].find!(&.name.==("CatalogSpecShop::NewsMailer")).facts.should eq({"mails" => "weekly"})
    found["tools"].map { |tool| {tool.name, tool.links} }.should eq [{"write_post", [{"endpoints", "POST /posts"}]}]
  ensure
    sections.try { |all| all.delete("spec"); all.delete("broken") }
  end

  it "describes JoobQ's jobs and schedules from its configuration" do
    joobq = JoobQ::Configure.new
    joobq.queues["catalog_spec"] = JoobQ::Queue(CatalogSpecShop::DigestJob).new("catalog_spec", 2)
    joobq.scheduler_configs = [{timezone: "UTC", cron_jobs: [{pattern: "0 3 * * *", job: "CatalogSpecShop::DigestJob", args: {} of String => YAML::Any}],
                                recurring_jobs: [{interval: 1.hour, job: "CatalogSpecShop::DigestJob", args: {} of String => YAML::Any}]}]
    Azu::Jobs::Catalog.jobs(joobq).map { |job| {job.name, job.facts} }.should eq [
      {"CatalogSpecShop::DigestJob", {"queue" => "catalog_spec", "workers" => "2"}},
    ]
    schedules = Azu::Jobs::Catalog.schedules(joobq)
    schedules.map(&.name).should eq ["CatalogSpecShop::DigestJob every 01:00:00", "CatalogSpecShop::DigestJob cron 0 3 * * *"]
    schedules.flat_map(&.links).uniq!.should eq [{"jobs", "CatalogSpecShop::DigestJob"}]
  end
end

describe CatalogMap do
  it "draws what is declared solid, and only what ran as seen" do
    map.lines.should eq [Line.new({"tables", "posts"}, {"tables", "authors"}, "author_id", false)]
    map.routes["Posts"].should eq [{"GET /posts", false}, {"POST /posts", false}]

    seen = Azu::Dev::Seen.new
    seen.record({"endpoints", "CatalogSpecShop::Users::IndexEndpoint"}, [{"tables", "authors"}, {"hosts", "api.example.com"}])
    drawn = map(seen)
    drawn.routes["Users"].should eq [{"GET /users", true}]
    drawn.degree(drawn.boxes.find!(&.name.==("Users"))).should eq({2, 0})
    drawn.degree(drawn.boxes.find!(&.name.==("authors"))).should eq({0, 2})
    drawn.lines.select(&.seen).should eq [
      Line.new({"services", "Users"}, {"tables", "authors"}, nil, true), Line.new({"services", "Users"}, {"hosts", "api.example.com"}, nil, true),
    ]
    drawn.boxes.map(&.node).should contain({"hosts", "api.example.com"})
  end

  it "says when a table that was used is not declared, and forgets an endpoint that is gone" do
    seen = Azu::Dev::Seen.new
    seen.record({"endpoints", "CatalogSpecShop::Users::IndexEndpoint"}, [{"tables", "legacy"}])
    seen.record({"endpoints", "Gone::Endpoint"}, [{"tables", "posts"}])
    drawn = map(seen)
    drawn.boxes.find!(&.name.==("legacy")).note.should eq "not declared"
    drawn.lines.count(&.seen).should eq 1
  end

  it "says how much it leaves out of a large application" do
    seen = Azu::Dev::Seen.new
    seen.record({"endpoints", "CatalogSpecShop::Users::IndexEndpoint"}, Array.new(300) { |i| {"hosts", "h#{i}.example.com"} })
    drawn = map(seen)
    drawn.boxes.size.should eq CatalogMap::MAX_BOXES
    drawn.boxes.first.section.should eq "services"
    drawn.omitted.should be > 100
  end
end

describe Azu::Dev::Seen do
  it "stops growing at its capacity" do
    seen = Azu::Dev::Seen.new(5)
    100.times { |i| seen.record({"endpoints", "E"}, [{"hosts", "h#{i}"}]) }
    20.times { |i| seen.record({"endpoints", "E#{i}"}, [] of {String, String}) }
    seen.full?.should be_true
    (seen.lines.size + seen.lines.values.sum(&.size)).should eq 5
  end

  it "is filled by the requests the monitor sees, by the whole name of the endpoint" do
    Azu::Dev::Seen.instance.clear
    settings = config
    settings.performance_enabled = true
    Azu.with_config(settings) do
      monitor = Azu::Handler::PerformanceMonitor.new(Azu::PerformanceMetrics.new)
      monitor.next = ->(context : HTTP::Server::Context) do
        settings.router.process(context)
        Azu::QueryStore.instance.record_query(%(SELECT 1 FROM "posts" JOIN authors ON true), [] of String, 0.1, 1_i64, nil, nil, nil, nil, nil, nil, nil, Fiber.current.object_id)
        nil
      end
      context, _ = create_context("GET", "/users")
      monitor.call(context)
      missing, _ = create_context("GET", "/nothing-here")
      monitor.call(missing) rescue nil
    end
    Azu::Dev::Seen.instance.lines.should eq({
      {"endpoints", "CatalogSpecShop::Users::IndexEndpoint"} => [{"tables", "posts"}, {"tables", "authors"}],
    })
  ensure
    Azu::Dev::Seen.instance.clear
    Azu::Dev::TraceStore.instance.clear
    Azu::QueryStore.instance.clear
  end
end

describe Azu::Handler::DevDashboard do
  it "keeps hostile names of the map inside their attributes" do
    Azu::Dev::Seen.instance.clear
    Azu::Dev::Seen.instance.record({"endpoints", "CatalogSpecShop::Users::IndexEndpoint"}, [{"hosts", %(x' onclick='alert(1)"><img src=x>)}])
    Azu.with_config(config) do
      html = Azu::Components::DevDashboardComponent.new(metrics: Azu::PerformanceMetrics.new).render
      html.should_not contain "<img src=x>"
      html.should_not contain "x' onclick='"
      lines = HTML.unescape(html[/data-map='([^']*)'/, 1])
      JSON.parse(lines).as_a.map(&.["to"].as_s).should contain %(hosts/x' onclick='alert(1)"><img src=x>)
    end
  ensure
    Azu::Dev::Seen.instance.clear
  end

  it "serves the catalog as a tab and as JSON, to this machine only" do
    get = ->(path : String, host : String) do
      context, io = create_context("GET", "/dev-dashboard#{path}", HTTP::Headers{"Host" => host})
      Azu::Handler::DevDashboard.new(metrics: Azu::PerformanceMetrics.new).call(context)
      context.response.close
      response = HTTP::Client::Response.from_io(io.rewind)
      {response.status_code, response.body}
    end
    Azu.with_config(config) do
      status, body = get.call("/catalog.json", "localhost:4000")
      status.should eq 200
      JSON.parse(body)["endpoints"].size.should eq 3

      status, page = get.call("", "localhost:4000")
      status.should eq 200
      page.should match(/<div id='azd-map' class='azd-map' hidden/)
      page.should match(/<details class='azd-map-list' id='azd-map-list' open/)
      page.should contain "data-box='services/Posts' data-kind='services' data-words='GET /posts CatalogSpecShop::Posts::IndexEndpoint"
      page.should contain "aria-label='Posts, service, 2 endpoints: uses 0, used by 0'"
      page.should_not contain "data-part='services'"

      status, page = get.call("/catalog/box?name=services/Posts", "localhost:4000")
      status.should eq 200
      page.should contain "CatalogSpecShop::Posts::CreateEndpoint"
      page.should contain "minLength 2, maxLength 50"

      status, body = get.call("/catalog.json", "evil.example.com")
      status.should eq 403
      body.should_not contain "CatalogSpecShop"
    end
  end
end
