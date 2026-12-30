require "../spec_helper"
require "log/spec"

private NAMES = %w[SPEC_DB_URL SPEC_REDIS_URL SPEC_KEY]

# Declares inside the block's own registry and environment.
private def declared(env : Hash(String, String) = {} of String => String, &)
  required = Azu::Env.required_at_boot
  Azu::Infrastructure.reset!
  Azu::Env.reset_required_at_boot!
  env.each { |name, value| ENV[name] = value }
  yield
ensure
  NAMES.each { |name| ENV.delete(name) }
  Azu::Infrastructure.reset!
  Azu::Env.reset_required_at_boot!
  required.try(&.each { |name| Azu::Env.require_at_boot(name) })
end

private def declare : Nil
  Azu.infrastructure do
    database :main, url: "SPEC_DB_URL", engine: :postgres
    redis :jobs, url: "SPEC_REDIS_URL"
    secret "SPEC_KEY"
  end
end

private def boot(environment : Azu::Environment) : Nil
  config = Azu::Configuration.new
  config.env = environment
  config.check_boot
end

describe "Azu.infrastructure" do
  it "keeps what was declared, in order" do
    declared do
      declare
      Azu::Infrastructure.resources.map { |one| {one.kind.to_s, one.name, one.variable, one.engine.to_s} }.should eq [
        {"Database", "main", "SPEC_DB_URL", "Postgres"}, {"Redis", "jobs", "SPEC_REDIS_URL", ""}, {"Secret", "SPEC_KEY", "SPEC_KEY", ""},
      ]
    end
  end

  it "takes one declaration, and names in other cases than those it can use are refused" do
    declared do
      Azu.infrastructure { secret "SPEC_KEY" }
      expect_raises(ArgumentError, "declared twice") { Azu.infrastructure { secret "SPEC_KEY" } }
      expect_raises(ArgumentError, "not a name") { Azu.infrastructure { redis "Jobs-1", url: "SPEC_REDIS_URL" } }
    end
  end

  it "refuses an address in place of a name, without repeating it" do
    declared do
      error = expect_raises(ArgumentError, "the name of an environment variable") do
        Azu.infrastructure { database :main, url: "postgres://shop:hunter2@db/shop" }
      end
      error.message.to_s.should_not contain "hunter2"
    end
  end

  it "stops the boot in a strict environment when something is missing, naming all of it" do
    declared({"SPEC_KEY" => "x"}) do
      declare
      error = expect_raises(Azu::Env::MissingError) { boot(Azu::Environment::Production) }
      error.names.should eq %w[SPEC_DB_URL SPEC_REDIS_URL]
      boot(Azu::Environment::Development)
    end
  end

  it "stops the boot when an address is of another kind, without showing it" do
    declared({"SPEC_KEY" => "x", "SPEC_DB_URL" => "mysql://shop:hunter2@db/shop", "SPEC_REDIS_URL" => "rediss://cache"}) do
      declare
      error = expect_raises(Azu::Configuration::BootError, "SPEC_DB_URL is not the address of a postgres server") { boot(Azu::Environment::Production) }
      error.message.to_s.should_not contain "hunter2"
      Log.capture("azu.infrastructure") do |logs|
        boot(Azu::Environment::Development)
        logs.check(:warn, /SPEC_DB_URL is not the address/)
      end
      ENV["SPEC_DB_URL"] = "postgresql://db/shop"
      boot(Azu::Environment::Production)
    end
  end

  it "is a section of the development catalog, without a value" do
    declared({"SPEC_KEY" => "hunter2"}) do
      declare
      entries = Azu::Instrumentation.catalog_sections["infrastructure"].call(Azu::CONFIG)
      entries.map(&.facts["set"]).should eq %w[no no yes]
      entries.first.facts["engine"].should eq "postgres"
      entries.to_json.should_not contain "hunter2"
    end
  end

  # Tools read the declaration from the source.
  it "does not compile with anything but literals and its three words" do
    {
      %(name = "X"; Azu.infrastructure { secret name })         => "must be a symbol or a string",
      %(Azu.infrastructure { redis url: "X", name: :jobs })     => "takes one name first",
      %(Azu.infrastructure { bucket :files, url: "X" })         => "not `bucket(",
      %(Azu.infrastructure { secret "A" if ENV.has_key?("B") }) => "takes `database`, `redis` and `secret`",
    }.each do |source, message|
      output = IO::Memory.new
      code = "require \"./src/azu\"\n#{source}"
      Process.run("crystal", ["build", "--no-codegen", "--no-color", "--stdin-filename", "infrastructure_check.cr"], input: IO::Memory.new(code), output: output, error: output).success?.should be_false
      output.to_s.should contain message
    end
  end
end
