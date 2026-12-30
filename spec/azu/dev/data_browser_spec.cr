require "../../spec_helper"
require "sqlite3"
require "../../support/postgres"
require "../../../src/azu/cql"
require "../../../src/azu/dev/dev"
require "../../support/integration_helpers"

include IntegrationHelpers

private alias Browser = Azu::Dev::DataBrowser
private alias Filter = Azu::Dev::DataBrowser::Filter
private alias Query = Azu::Dev::DataBrowser::Query
private alias Box = Azu::Dev::SQLBox

# What `Dev::DataBrowser` and `Dev::SQLBox` show of a real database, and who may ask for it.
module DataBrowserSpec
  # The store and its feed belong to every spec: what a block does to them is undone.
  def self.borrow_store(&)
    installed, enabled = Azu::CQL::Instrumentor.installed?, Azu::QueryStore.instance.enabled?
    yield
  ensure
    Azu::CQL::Instrumentor.uninstall unless installed
    Azu::QueryStore.instance.enabled = enabled || false
    Azu::QueryStore.instance.adapter = nil # the specs of the other files expect no database
  end

  def self.declare(url : String, driver : Symbol? = nil) : CQL::Schema
    borrow_store { declared(url, driver).tap { |schema| seed(schema) } }
  end

  private def self.declared(url : String, driver : Symbol?) : CQL::Schema
    Azu::CQL.schema(:data_browser_spec, url, driver: driver) do
      table :db_people do
        primary :id, Int64
        column :name, String
        column :api_token, String, null: true
        column :admin, Bool, null: true
        column :height, Float64, null: true
      end
      table :db_notes do
        primary :id, Int64
        column :author_id, Int64
        column :body, String, null: true
        foreign_key :author_id, references: :db_people
      end
    end
  end

  def self.seed(schema : CQL::Schema) : Nil
    ["db_notes", "db_people"].each { |table| schema.exec("DROP TABLE IF EXISTS #{table}") }
    schema.build
    schema.exec("INSERT INTO db_people (name, api_token, admin, height) VALUES ('Ada', 'PLANTED-SECRET', TRUE, 1.65), ('100% Bob', NULL, FALSE, 1.8), ('o''Neil', 'x', NULL, NULL)")
    schema.exec("INSERT INTO db_notes (author_id, body) SELECT p.id, 'note' FROM db_people p, db_people q, db_people r, db_people s, db_people t")
  end

  class_getter sqlite : CQL::Schema { declare("sqlite3://#{File.tempname("azu-browser", ".db")}") }

  def self.post(path : String, body : String, headers : HTTP::Headers? = nil, remote = "127.0.0.1") : {Int32, JSON::Any}
    headers ||= HTTP::Headers{"X-Requested-With" => "azu-dashboard", "Host" => "localhost:4000"}
    context, io = create_context_with_remote_addr("POST", "/dev-dashboard/#{path}", remote, headers)
    context.request.body = IO::Memory.new(body)
    Azu::Handler::DevDashboard.new.call(context)
    {context.response.status_code, JSON.parse(get_response_body(context, io))}
  end
end

private def names(page : Browser::Page) : Array(String?)
  page.rows.map(&.[1])
end

private def check(box : Box, sql : String) : Box::Problem?
  box.validate(sql)
  nil
rescue ex : Box::Refused
  ex.problem
end

# The same examples on each database, asked through the adapter of the CQL bridge.
private macro reads(schema)
  it "reads a page, the primary key deciding the order" do
    page = Browser.new(Azu::CQL::SchemaAdapter.new({{ schema }})).page(Query.new("db_notes"))
    page.rows.size.should eq 50
    page.rows.first.first.should eq "1"
    page.more?.should be_true
    page.total.should eq 243
    last = Browser.new(Azu::CQL::SchemaAdapter.new({{ schema }})).page(Query.new("db_notes", page: 5))
    last.rows.size.should eq 43
    last.more?.should be_false
    last.rows.last.first.should eq "243"
  end

  it "sorts and filters by the type of the column" do
    browser = Browser.new(Azu::CQL::SchemaAdapter.new({{ schema }}))
    by = ->(column : String, op : String, value : String) { names(browser.page(Query.new("db_people", filters: [Filter.new(column, op, value)]))) }
    names(browser.page(Query.new("db_people", sort: "id", desc: true))).should eq ["o'Neil", "100% Bob", "Ada"]
    by.call("id", "=", "2").should eq ["100% Bob"]
    by.call("id", "!=", "2").should eq ["Ada", "o'Neil"]
    by.call("id", ">=", "2").should eq ["100% Bob", "o'Neil"]
    by.call("height", ">", "1.7").should eq ["100% Bob"]
    by.call("admin", "=", "true").should eq ["Ada"]
    by.call("admin", "is null", "").should eq ["o'Neil"]
    by.call("api_token", "is not null", "").should eq ["Ada", "o'Neil"]
    by.call("name", "=", "o'Neil").should eq ["o'Neil"]
    by.call("name", "=", "' OR 1=1 --").should be_empty
    by.call("name", "contains", "ADA").should eq ["Ada"]
    by.call("name", "contains", "%").should eq ["100% Bob"] # a sign, not a pattern
    by.call("id", "contains", "2").should eq ["100% Bob"]
  end

  it "keeps a secret in the database until it is asked for" do
    browser = Browser.new(Azu::CQL::SchemaAdapter.new({{ schema }}))
    page = browser.page(Query.new("db_people"))
    page.hidden.should eq ["api_token"]
    page.rows.map(&.[2]).should eq ["", nil, ""]
    page.to_json.should_not contain "PLANTED-SECRET"
    browser.page(Query.new("db_people", reveal: ["api_token"])).rows.first[2].should eq "PLANTED-SECRET"
  end

  it "gives the same rows as a statement that the editor takes" do
    adapter = Azu::CQL::SchemaAdapter.new({{ schema }})
    page = Browser.new(adapter).page(Query.new("db_people", sort: "name", filters: [Filter.new("name", "contains", "'"), Filter.new("id", ">", "1")]))
    box = Box.new(adapter)
    box.validate(page.sql).valid?.should be_true
    result = box.run(page.sql, "run")
    result.rows.map(&.first).should eq page.rows.map(&.first)
    result.secrets.should eq ["api_token"]
  end

  it "has the database check a statement without running it, and points at what is wrong" do
    box = Box.new(Azu::CQL::SchemaAdapter.new({{ schema }}))
    box.validate("SELECT name -- all\nFROM db_people;").planned?.should be_true

    found = check(box, "SELECT *\nFROM db_peple").not_nil!
    found.error.should contain "db_peple"
    {found.line, found.column, found.length, found.suggestion}.should eq({2, 6, 8, "db_people"})

    found = check(box, "SELECT p.nmae FROM db_people p").not_nil!
    {found.line, found.column, found.length, found.suggestion}.should eq({1, 10, 4, "name"})

    found = check(box, "SELECT * FORM db_people").not_nil!
    found.error.should contain "syntax error"
    {found.offset, found.length}.should eq({9, 4})

    check(box, "SELECT nothing_like_it FROM db_people").not_nil!.suggestion.should be_nil
    check(box, "SELECT * FROM db_people WHERE").not_nil!.error.should match /incomplete input|end of input/
    check(box, "SELECT (1").not_nil!.error.should eq "This parenthesis is never closed"
  end
end

describe Azu::Dev::DataBrowser do
  describe "on SQLite" do
    reads DataBrowserSpec.sqlite
  end

  (Azu::CQL::Driver::ENGINE_AVAILABLE ? [:engine, :db] : [:db]).each do |driver|
    describe "on PostgreSQL (#{driver})" do
      schema = nil.as(CQL::Schema?)
      before_each do
        PostgresSpec.require!
        schema ||= DataBrowserSpec.declare(PostgresSpec.url, driver)
      end
      after_all { schema.try(&.close) }
      reads schema.not_nil!
    end
  end

  it "knows a secret's name, and that an author is none" do
    %w[password_digest api_key token session_id SECRET].each { |name| Browser.secret?(name).should be_true }
    %w[author_id author name authored_at keyboard].each { |name| Browser.secret?(name).should be_false }
    Browser.secret?("authorization").should be_true
  end

  it "refuses what the schema does not declare, and a value its column cannot hold" do
    browser = Browser.new(Azu::CQL::SchemaAdapter.new(DataBrowserSpec.sqlite))
    expect_raises(Browser::Refused, "No declared table has this name") { browser.page(Query.new("sqlite_master")) }
    expect_raises(Browser::Refused, "db_people has no such column") { browser.page(Query.new("db_people", sort: "id; --")) }
    expect_raises(Browser::Refused, "db_people has no such column") { browser.page(Query.new("db_people", filters: [Filter.new("1=1 --", "=", "1")])) }
    expect_raises(Browser::Refused, "No such comparison") { browser.page(Query.new("db_people", filters: [Filter.new("id", "= 1 OR 1 =", "1")])) }
    expect_raises(Browser::Refused, "id takes a whole number") { browser.page(Query.new("db_people", filters: [Filter.new("id", "=", "1 OR 1=1")])) }
    expect_raises(Browser::Refused, "admin takes true or false") { browser.page(Query.new("db_people", filters: [Filter.new("admin", "=", "maybe")])) }
    expect_raises(Browser::Refused, "At most 10 filters") { browser.page(Query.new("db_people", filters: Array.new(11) { Filter.new("id", "=", "1") })) }
  end

  it "quotes the names of a table and its columns" do
    adapter = OddAdapter.new(DataBrowserSpec.sqlite)
    page = Browser.new(adapter).page(Query.new(OddAdapter::TABLE, sort: OddAdapter::COLUMN, filters: [Filter.new(OddAdapter::COLUMN, "contains", "<b>")]))
    page.rows.should eq [["1", "<b>here</b>"]]
    Box.new(adapter).run(page.sql, "run").rows.should eq page.rows
    Browser.new(Azu::CQL::SchemaAdapter.new(DataBrowserSpec.sqlite)).page(Query.new("db_people")).total.should eq 3
  end

  it "shows the rows of an integration that binds no values, and says it cannot filter" do
    browser = Browser.new(PlainAdapter.new)
    browser.page(Query.new("things")).rows.should eq [["1"]]
    expect_raises(NotImplementedError) { browser.page(Query.new("things", filters: [Filter.new("id", "=", "1")])) }
  end

  describe "over HTTP" do
    around_each do |example|
      DataBrowserSpec.borrow_store do
        Azu::QueryStore.instance.adapter = Azu::CQL::SchemaAdapter.new(DataBrowserSpec.sqlite)
        with_azu_env(Azu::Environment::Development) { example.run }
      end
    end

    it "answers a page, a refusal and a request it cannot read" do
      status, page = DataBrowserSpec.post("data", %({"table":"db_people","filters":[{"column":"id","op":"=","value":"1"}]}))
      status.should eq 200
      page["columns"].as_a.should eq ["id", "name", "api_token", "admin", "height"]
      page["rows"].as_a.size.should eq 1
      page["total"].as_i.should eq 1
      DataBrowserSpec.post("data", %({"table":"nope"})).should eq({422, JSON.parse(%({"error":"No declared table has this name"}))})
      DataBrowserSpec.post("data", %({"page":1}))[0].should eq 400
      DataBrowserSpec.post("data", "not json")[0].should eq 400
    end

    it "is not counted as a query of the app" do
      Azu::QueryStore.instance.clear
      Azu::CQL::Instrumentor.install
      DataBrowserSpec.post("data", %({"table":"db_people"}))
      DataBrowserSpec.post("sql", %({"sql":"SELECT 1","mode":"validate"}))
      Azu::QueryStore.instance.queries.should be_empty
    ensure
      Azu::QueryStore.instance.clear
    end

    {"data" => %({"table":"db_people"}), "sql" => %({"sql":"SELECT 1","mode":"validate"})}.each do |path, body|
      it "answers #{path} to the dashboard's own page on this machine only" do
        DataBrowserSpec.post(path, body)[0].should eq 200
        DataBrowserSpec.post(path, body, remote: "10.0.0.5")[0].should eq 404
        DataBrowserSpec.post(path, body, HTTP::Headers{"Host" => "localhost:4000"})[0].should eq 403
        DataBrowserSpec.post(path, body, HTTP::Headers{"X-Requested-With" => "azu-dashboard", "Host" => "localhost:4000", "Origin" => "http://evil.test"})[0].should eq 403
        DataBrowserSpec.post(path, body, HTTP::Headers{"X-Requested-With" => "azu-dashboard", "Host" => "evil.test:4000", "Origin" => "http://evil.test:4000"})[0].should eq 403
        DataBrowserSpec.post(path, body, HTTP::Headers{"X-Requested-With" => "azu-dashboard", "Host" => "localhost:4000", "X-Forwarded-For" => "203.0.113.9"})[0].should eq 403
        Azu::Handler::CSRF.exempt?("/dev-dashboard/#{path}").should be_true
        Azu.current_config.database.playground = false
        DataBrowserSpec.post(path, body)[0].should eq 404
      ensure
        Azu.current_config.database.playground = true
      end
    end

    it "answers 200 for a statement that is wrong when asked to check it, and 400 or 422 when asked to run it" do
      status, answer = DataBrowserSpec.post("sql", %({"sql":"DELETE FROM db_people","mode":"validate"}))
      {status, answer["valid"].as_bool, answer["problem"]["offset"].as_i}.should eq({200, false, 0})
      DataBrowserSpec.post("sql", %({"sql":"DELETE FROM db_people"}))[0].should eq 400
      DataBrowserSpec.post("sql", %({"sql":"SELECT * FROM nope"})).should eq({422, JSON.parse(%({"error":"no such table: nope","line":1,"column":15,"offset":14,"length":4}))})
      DataBrowserSpec.post("sql", %({"sql":"SELECT 1","mode":"commit"}))[0].should eq 400
    end

    it "offers the tables on the page, with names only" do
      Azu::QueryStore.instance.enabled = true
      html = Azu::Components::DevDashboardComponent.new(Azu::PerformanceMetrics.new).render
      html.should contain "data-table='db_people'"
      html.should contain "id='azd-sql'"
      html.should_not contain "PLANTED-SECRET"
      html.should_not contain %(odd "name")
      Azu::QueryStore.instance.adapter = nil
      html = Azu::Components::DevDashboardComponent.new(Azu::PerformanceMetrics.new).render
      html.should_not contain "id='azd-sql'"
      html.should contain "No database to browse"
    end
  end
end

# An integration that has tables and reads, and binds nothing.
private class PlainAdapter < Azu::DatabaseAdapter
  def tables : Array(Azu::DatabaseAdapter::Table)?
    [Azu::DatabaseAdapter::Table.new("things", [Azu::DatabaseAdapter::Column.new("id", "BIGINT", false, true)], [] of Azu::DatabaseAdapter::Reference)]
  end

  def read_only(sql : String, limit : Int32) : {Array(String), Array(Array(String?))}
    {["id"], [["1"] of String?]}
  end

  def pool : Azu::PoolSnapshot?
  end

  def dialect : String
    "sqlite"
  end
end

# A real database with a table that a schema of CQL could not declare.
private class OddAdapter < Azu::CQL::SchemaAdapter
  TABLE  = %(odd "name"; DROP TABLE db_people; --)
  COLUMN = %(it's "odd")

  def initialize(schema : CQL::Schema)
    super(schema)
    table = %("#{TABLE.gsub('"', "\"\"")}")
    column = %("#{COLUMN.gsub('"', "\"\"")}")
    schema.exec("CREATE TABLE IF NOT EXISTS #{table} (id INTEGER PRIMARY KEY, #{column} TEXT)")
    schema.exec("INSERT OR IGNORE INTO #{table} VALUES (1, '<b>here</b>'), (2, 'there')")
  end

  def tables : Array(Azu::DatabaseAdapter::Table)?
    columns = [Azu::DatabaseAdapter::Column.new("id", "BIGINT", false, true), Azu::DatabaseAdapter::Column.new(COLUMN, "TEXT", true, false)]
    [Azu::DatabaseAdapter::Table.new(TABLE, columns, [] of Azu::DatabaseAdapter::Reference)]
  end
end
