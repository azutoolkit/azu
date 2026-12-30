require "../../spec_helper"
require "file_utils"
require "sqlite3"
require "../../support/integration_helpers"
require "../../../src/azu/dev/dev"
require "../../../src/azu/dev/cql_runner/program"

include IntegrationHelpers

private FIXTURES = "spec/fixtures/cql_runner"

private class Attached < Azu::DatabaseAdapter
  def read_only(sql : String, limit : Int32) : {Array(String), Array(Array(String?))}
    {[] of String, [] of Array(String?)}
  end

  def pool : Azu::PoolSnapshot?
  end

  def dialect : String
    "sqlite"
  end
end

private struct Row
  def initialize(@id : Int32)
  end

  def attributes
    {:id => @id, :name => nil} of Symbol => Int32?
  end
end

private def runner_config : Azu::Configuration
  config = Azu::Configuration.new
  config.cql_runner.requires = ["#{FIXTURES}/config.cr", "#{FIXTURES}/schema.cr", "#{FIXTURES}/models/**"]
  config
end

# What the dashboard answers this machine's browser, for an app whose files are those of *config*.
private def run_in_dashboard(body : String, config : Azu::Configuration) : String
  settings = Azu::CONFIG.cql_runner
  requires = settings.requires
  settings.requires = config.cql_runner.requires
  headers = HTTP::Headers{"Host" => "127.0.0.1:4000", "Origin" => "http://127.0.0.1:4000", "X-Requested-With" => "azu-dashboard"}
  context, io = create_context("POST", "/dev-dashboard/cql", headers, body)
  context.request.remote_address = Socket::IPAddress.new("127.0.0.1", 0)
  with_azu_env(Azu::Environment::Development) { Azu::Handler::DevDashboard.new.call(context) }
  get_response_body(context, io)
ensure
  settings.requires = requires if settings && requires
end

describe Azu::Dev::CQLRunner do
  previous = nil.as(Azu::DatabaseAdapter?)
  before_each do
    previous = Azu::QueryStore.instance.adapter
    Azu::QueryStore.instance.adapter = Attached.new
  end
  after_each { Azu::QueryStore.instance.adapter = previous }

  describe ".unavailable" do
    it "names what is missing" do
      config = runner_config
      Azu::Dev::CQLRunner.unavailable(config).should be_nil

      config.cql_runner.requires = ["src/initializers/nope.cr"]
      Azu::Dev::CQLRunner.unavailable(config).to_s.should contain "src/initializers/nope.cr does not exist"
      config.cql_runner.enabled = false
      Azu::Dev::CQLRunner.unavailable(config).to_s.should contain "switched off"
      expect_raises(Azu::Dev::CQLRunner::Unavailable, "switched off") { Azu::Dev::CQLRunner.run("1", config: config) }

      Azu::QueryStore.instance.adapter = nil
      Azu::Dev::CQLRunner.unavailable(runner_config).to_s.should contain "No database is attached"
    end
  end

  it "leaves out a models directory the app does not have" do
    source = Azu::Dev::CQLRunner.program("1", Dir.current, ["#{FIXTURES}/config.cr", "#{FIXTURES}/none/**"])
    source.should contain %(require "#{FIXTURES}/config.cr")
    source.should_not contain "none"
  end

  it "checks the syntax without compiling, at its place in the snippet" do
    config = runner_config
    # Not formatted, unknown names: still syntax that can be read
    verdict = Azu::Dev::CQLRunner.syntax("Nope . where( a:1 )", config: config).not_nil!
    verdict.valid.should be_true
    verdict.types.should be_false

    problem = Azu::Dev::CQLRunner.syntax(%[x = "é"\ny = )], config: config).not_nil!.problem.not_nil!
    problem.error.should contain "unexpected token"
    {problem.line, problem.column, problem.offset, problem.length}.should eq({2, 5, 12, 1})

    # What is missing at the end is about the last letter
    problem = Azu::Dev::CQLRunner.syntax("Person.where(id: 1\n\n", config: config).not_nil!.problem.not_nil!
    problem.error.should contain "expecting token ')'"
    {problem.line, problem.column, problem.offset}.should eq({1, 18, 17})

    # More than a pipe holds, and no answer in time
    Azu::Dev::CQLRunner.syntax("1 + 1\n" * 40_000, config: config).not_nil!.valid.should be_true
    Azu::Dev::CQLRunner.syntax("1", config: config, timeout: 1.nanosecond).should be_nil
    config.cql_runner.enabled = false
    expect_raises(Azu::Dev::CQLRunner::Unavailable) { Azu::Dev::CQLRunner.syntax("1", config: config) }
    expect_raises(Azu::Dev::CQLRunner::Unavailable) { Azu::Dev::CQLRunner.check("1", config: config) }
  end

  it "checks names and types without running, and the syntax during that" do
    ENV["CQL_RUNNER_DB"] = "sqlite3:///nowhere/at/all.db"
    config = runner_config
    marker = File.tempname("azu-cql-check")
    found = ::Channel(Azu::Dev::CQLRunner::Verdict).new
    spawn { found.send Azu::Dev::CQLRunner.check(%(File.write(#{marker.inspect}, "ran")\nPerson.wher(name: "Ada")), config: config) }
    Fiber.yield
    expect_raises(Azu::Dev::CQLRunner::Busy) { Azu::Dev::CQLRunner.check("1", config: config) }
    Azu::Dev::CQLRunner.syntax("1", config: config).not_nil!.valid.should be_true

    verdict = found.receive
    verdict.valid.should be_false
    problem = verdict.problem.not_nil!
    problem.error.should contain "undefined method 'wher'"
    {problem.line, problem.column, problem.length, problem.suggestion}.should eq({2, 8, 4, "where"})

    answer = JSON.parse(run_in_dashboard({code: %(File.write(#{marker.inspect}, "ran")), mode: "check"}.to_json, config))
    answer["valid"].as_bool.should be_true
    answer["types"].as_bool.should be_true
    File.exists?(marker).should be_false
    JSON.parse(run_in_dashboard(%[{"code":"(","mode":"validate"}], config))["problem"]["line"].as_i.should eq 1
  ensure
    ENV.delete("CQL_RUNNER_DB")
  end

  # One example, since every run compiles a program.
  it "runs snippets against the app's models, keeping their changes only on commit" do
    database = File.tempname("azu-cql-runner", ".db")
    DB.open("sqlite3://#{database}") { |db| db.exec "CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL)" }
    ENV["CQL_RUNNER_DB"] = "sqlite3://#{database}"
    people = -> { DB.open("sqlite3://#{database}", &.query_all("SELECT name FROM people", as: String)) }
    config = runner_config

    outcome = Azu::Dev::CQLRunner.run(%(puts "hi"\nPerson.create!(name: "Ada")\nPerson.where(name: "Ada")), config: config)
    outcome.error.should be_nil
    outcome.stage.should eq "done"
    outcome.output.should eq "hi\n"
    result = outcome.result.not_nil!
    result["error"].raw.should be_nil
    result["value"]["columns"].as_a.should contain "name"
    result["value"]["rows"].as_a.size.should eq 1
    result["statements"].as_a.map(&.["sql"].as_s).join.should contain "INSERT INTO people"
    result["committed"].as_bool.should be_false
    people.call.should be_empty

    outcome = Azu::Dev::CQLRunner.run(%(Person.create!(name: "Lost")\nraise "stop"), commit: true, config: config)
    outcome.result.not_nil!["error"].as_s.should eq "Exception: stop"
    outcome.result.not_nil!["committed"].as_bool.should be_false
    people.call.should be_empty

    outcome = Azu::Dev::CQLRunner.run(%(Person.create!(name: "Kept")\nPerson.count), commit: true, config: config)
    outcome.result.not_nil!["value"]["text"].as_s.should eq "1"
    outcome.result.not_nil!["committed"].as_bool.should be_true
    people.call.should eq ["Kept"]

    snippet = <<-CRYSTAL
      Person.create!(name: "Grace")
      2.times { Person.where(name: "Grace").all }
      Person.where(name: "Kept")
      CRYSTAL
    outcome = Azu::Dev::CQLRunner.run(snippet, commit: true, config: config, mode: :explain)
    result = outcome.result.not_nil!
    result["error"].raw.should be_nil
    result["committed"].as_bool.should be_false
    plans = result["plans"].as_a
    plans.size.should eq 3 # `create!` reads its row back
    result["plan_count"].as_i.should eq 3
    plans[0]["sql"].as_s.should contain "INSERT INTO people"
    plans[0]["error"]?.should be_nil
    plans[2]["count"].as_i.should eq 3 # `all` twice, and the relation the snippet ends with
    plans[2]["text"].as_s.should contain "SCAN people"
    people.call.should eq ["Kept"]

    # Through the dashboard: SQLite has no ANALYZE, so the plan comes without times.
    outcome = JSON.parse(run_in_dashboard(%({"code":"Person.count","commit":true,"mode":"explain_analyze"}), config))
    outcome["result"]["analyzes"].as_bool.should be_false
    outcome["result"]["plans"][0]["analyzed"].as_bool.should be_false
    outcome["result"]["plans"][0]["text"].as_s.should contain "people"

    outcome = Azu::Dev::CQLRunner.run(%(Person.count\nraise "stop"), config: config, mode: :explain)
    outcome.result.not_nil!["error"].as_s.should eq "Exception: stop"
    outcome.result.not_nil!["plans"].raw.should be_nil

    outcome = Azu::Dev::CQLRunner.run("Person.count\nPerson.nope", config: config)
    outcome.stage.should eq "compile"
    outcome.line.should eq 2
    outcome.error.to_s.should contain "undefined method 'nope'"
    outcome.problem.try { |problem| {problem.column, problem.length} }.should eq({8, 4})

    outcome = Azu::Dev::CQLRunner.run("Person.count", config: config, compile_timeout: 5.milliseconds)
    outcome.stage.should eq "compile"
    outcome.error.to_s.should contain "took more than"
  ensure
    ENV.delete("CQL_RUNNER_DB")
    FileUtils.rm_rf(["#{database}", "#{database}-wal", "#{database}-shm"]) if database
  end

  it "refuses a second run while one is in progress" do
    busy = Channel(Exception?).new
    spawn { Azu::Dev::CQLRunner.run("1", config: runner_config, compile_timeout: 200.milliseconds); busy.send(nil) }
    Fiber.yield
    expect_raises(Azu::Dev::CQLRunner::Busy) { Azu::Dev::CQLRunner.run("1", config: runner_config) }
    busy.receive
  end
end

describe Azu::Dev::CQLProgram do
  it "makes a table of records, named tuples and hashes" do
    value = Azu::Dev::CQLProgram.describe([Row.new(1), Row.new(2)])
    value.columns.should eq ["id", "name"]
    value.rows.should eq [["1", nil], ["2", nil]]
    Azu::Dev::CQLProgram.describe(Row.new(3)).rows.should eq [["3", nil]]
    Azu::Dev::CQLProgram.describe([{a: 1, b: Bytes.new(3)}]).rows.should eq [["1", "<3 bytes>"]]
    Azu::Dev::CQLProgram.describe({"a" => 1}).columns.should eq ["a"]
  end

  it "shows other values as text, and cuts long ones" do
    Azu::Dev::CQLProgram.describe(nil).text.should eq "nil"
    Azu::Dev::CQLProgram.describe("plain").text.should eq "plain"
    Azu::Dev::CQLProgram.describe([1, 2]).text.should eq "[1,\n 2]"
    Azu::Dev::CQLProgram.describe([] of Row).text.should eq "No rows"
    Azu::Dev::CQLProgram.describe("x" * 30_000).truncated.should be_true

    many = Azu::Dev::CQLProgram.describe((1..).each.map { |id| Row.new(id) })
    many.rows.not_nil!.size.should eq Azu::Dev::CQLProgram::MAX_ROWS
    many.truncated.should be_true
  end
end

describe Azu::Dev::CQLProgram::Plans do
  it "explains what has a plan, however it is written, and at most 20 statements" do
    schema = Azu::CQL.schema(:plans, "sqlite3::memory:") { }
    plans = Azu::Dev::CQLProgram::Plans.new(Azu::CQL::SchemaAdapter.new(schema), analyze: true)
    schema.transaction do
      plans.watch do
        schema.exec("CREATE TABLE plans (id INTEGER)")
        schema.exec("/* tagged */ -- by hand\nSELECT 0 FROM plans")
        schema.exec("WITH all_plans AS (SELECT id FROM plans) SELECT id FROM all_plans")
        expect_raises(Exception) { schema.exec("SELECT nope FROM plans") }
        21.times { |i| schema.exec("SELECT #{i + 1} FROM plans") }
      end
      found = plans.explain
      plans.size.should eq 23
      found.size.should eq Azu::Dev::CQLProgram::Plans::MAX
      found.first.sql.should contain "tagged"
      found.map(&.error).uniq!.should eq [nil]
      found.all?(&.text.to_s.includes?("SCAN")).should be_true
      found.none?(&.analyzed).should be_true
    end
  end
end
