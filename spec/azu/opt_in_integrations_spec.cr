require "../spec_helper"
require "file_utils"

# Azu core must stay usable without the cql and joobq shards: anything that needs one lives in
# an opt-in directory that src/azu.cr does not glob. `dev` (the dashboard and performance tooling) and
# `testing` (the in-process test client) and `contract` (runtime contracts) are opt-in too, but need no extra shard; `runs` needs joobq, `http2` and `http3` the shard of their name.
describe "opt-in database integrations" do
  opt_in_dirs = %w(ai cloud contract cql dev features flight_recorder http2 http3 inertia joobq mail mailbox mcp native runs sim storage testing verify vite)

  it "does not glob the whole azu directory" do
    File.read("src/azu.cr").should_not contain(%(require "./azu/**"))
  end

  it "loads every core directory explicitly (a new directory must be added to src/azu.cr)" do
    core = Dir.children("src/azu").select { |name| File.directory?("src/azu/#{name}") && !opt_in_dirs.includes?(name) }
    source = File.read("src/azu.cr")
    missing = core.reject { |name| source.includes?(%(require "./azu/#{name}/**")) }
    missing.should be_empty
  end

  it "keeps `require \"cql\"` and `require \"joobq\"` inside opt-in directories" do
    offenders = Dir.glob("src/azu/**/*.cr").select do |path|
      next false if opt_in_dirs.any? { |dir| path.starts_with?("src/azu/#{dir}/") }
      File.read(path).each_line.any? { |line| line.strip.starts_with?(%(require "cql")) || line.strip.starts_with?(%(require "joobq")) }
    end
    offenders.should be_empty
  end

  {"http2", "http3"}.each do |shard|
    it "keeps `require \"#{shard}\"` inside opt-in directories" do
      offenders = Dir.glob("src/azu/**/*.cr").select do |path|
        next false if opt_in_dirs.any? { |dir| path.starts_with?("src/azu/#{dir}/") }
        File.read(path).each_line.any? { |line| line.strip.starts_with?(%(require "#{shard})) }
      end
      offenders.should be_empty
    end
  end

  it "does not require opt-in directories from core files" do
    core = Dir.glob("src/azu/**/*.cr").reject { |path| opt_in_dirs.any? { |dir| path.starts_with?("src/azu/#{dir}/") } }
    offenders = core.select do |path|
      File.read(path).each_line.any? do |line|
        stripped = line.strip
        stripped.starts_with?("require") && opt_in_dirs.any? { |dir| stripped.includes?("/#{dir}/") || stripped.includes?(%("azu/#{dir}")) }
      end
    end
    offenders.should be_empty
  end
end

# Which dev tooling a program that requires `requires` ends up with, found by asking the compiler.
private def loaded_dev_constants(requires : String, flags : Array(String) = [] of String) : Array(String)
  dir = File.tempname("azu-dev")
  Dir.mkdir_p(dir)
  program = File.join(dir, "main.cr")
  File.write(program, <<-CR)
    #{requires}
    {% begin %}
      {% names = [] of String %}
      {% for name in %w(PerformanceMetrics PerformanceReporter DevelopmentTools Testing AI Mail Mailer Vite Inertia Features) %}
        {% names << name if Azu.has_constant?(name) %}
      {% end %}
      {% for name in %w(DevDashboard PerformanceMonitor) %}
        {% names << "Handler::\#{name.id}" if Azu::Handler.has_constant?(name) %}
      {% end %}
      {% names << "Configuration#development_tools" if Azu::Configuration.has_method?("development_tools") %}
      {% puts "LOADED:" + names.join(",") %}
    {% end %}
    CR
  search_path = [File.expand_path("../../src", __DIR__), File.expand_path("../../lib", __DIR__), `crystal env CRYSTAL_PATH`.strip].join(':')
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("crystal", ["build", "--no-codegen", "--no-color", program, *flags], env: {"CRYSTAL_PATH" => search_path, "PERFORMANCE_MONITORING" => nil}, output: output, error: error)
  fail "child program failed:\n#{error}" unless status.success?

  line = output.to_s.lines.find(&.starts_with?("LOADED:")) || fail("no report in:\n#{output}")
  line.lchop("LOADED:").split(',', remove_empty: true)
ensure
  FileUtils.rm_rf(dir) if dir
end

describe "opt-in test client" do
  it "is loaded by `require \"azu/testing\"` and not by `require \"azu\"`" do
    next pending!("crystal is not installed") unless Process.find_executable("crystal")

    loaded_dev_constants(%(require "azu")).should be_empty
    loaded_dev_constants(%(require "azu/testing")).should eq ["Testing"]
  end
end

describe "opt-in ai" do
  it "is loaded by `require \"azu/ai\"` and not by `require \"azu\"`" do
    next pending!("crystal is not installed") unless Process.find_executable("crystal")

    loaded_dev_constants(%(require "azu/ai")).should eq ["AI"]
  end
end

describe "opt-in mail" do
  it "is loaded by `require \"azu/mail\"` and not by `require \"azu\"`" do
    next pending!("crystal is not installed") unless Process.find_executable("crystal")

    loaded_dev_constants(%(require "azu")).should be_empty
    loaded_dev_constants(%(require "azu/mail")).should eq ["Mail", "Mailer"]
  end
end

describe "opt-in vite" do
  it "is loaded by `require \"azu/vite\"` and not by `require \"azu\"`" do
    next pending!("crystal is not installed") unless Process.find_executable("crystal")

    loaded_dev_constants(%(require "azu/vite")).should eq ["Vite"]
  end
end

describe "opt-in inertia" do
  it "is loaded by `require \"azu/inertia\"` and not by `require \"azu\"`" do
    next pending!("crystal is not installed") unless Process.find_executable("crystal")

    loaded_dev_constants(%(require "azu/inertia")).should eq ["Inertia"]
  end
end

describe "opt-in features" do
  it "is loaded by `require \"azu/features\"` and not by `require \"azu\"`" do
    next pending!("crystal is not installed") unless Process.find_executable("crystal")

    loaded_dev_constants(%(require "azu/features")).should eq ["Features"]
  end
end

describe "opt-in development tooling" do
  everything = %w(PerformanceMetrics PerformanceReporter DevelopmentTools Handler::DevDashboard Handler::PerformanceMonitor Configuration#development_tools)

  it "is not loaded by `require \"azu\"`" do
    next pending!("crystal is not installed") unless Process.find_executable("crystal")

    loaded_dev_constants(%(require "azu")).should be_empty
  end

  it "is loaded by `require \"azu/dev\"`" do
    next pending!("crystal is not installed") unless Process.find_executable("crystal")

    loaded_dev_constants(%(require "azu"\nrequire "azu/dev")).sort.should eq everything.sort
  end

  it "is loaded by `require \"azu\"` when built with -Dperformance_monitoring" do
    next pending!("crystal is not installed") unless Process.find_executable("crystal")

    loaded_dev_constants(%(require "azu"), ["-Dperformance_monitoring"]).sort.should eq everything.sort
  end
end
