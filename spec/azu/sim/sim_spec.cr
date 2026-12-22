# The simulator replaces the clock and the scheduler of the whole program, so these specs are their own
# build: `crystal spec -Dazu_sim spec/azu/sim`. Without the flag the file is empty.
{% if flag?(:azu_sim) %}
  require "spec"
  require "../../../src/azu/sim/sqlite"

  module SimSpec
    struct Slow
      include Azu::Routable

      def call(context : HTTP::Server::Context)
        sleep 5.milliseconds
        context.response << "id=#{UUID.random} at=#{Time.utc.to_unix_ms} token=#{Random::Secure.hex(4)}"
      end
    end

    struct Boom
      include Azu::Routable

      def call(context : HTTP::Server::Context)
        raise "kaput"
      end
    end

    APP = Azu::App.new.tap do |app|
      app.config.env = Azu::Environment::Test
      app.routes do
        get "/slow", Slow
        get "/boom", Boom
      end
    end

    class_property counter = 0

    def self.run(seed : UInt64, faults = Azu::Sim::Faults.new, &block : Azu::Sim::Context ->) : Azu::Sim::Result
      scenario = Azu::Sim::Scenario.new("spec", ->(context : Azu::Sim::Context) { block.call(context); nil })
      Azu::Sim::Runner.new(faults).run(scenario, seed)
    end

    # Five flows that read a counter, wait on a request, and write what they read plus one.
    def self.lost_update(seed : UInt64, faults = Azu::Sim::Faults.new) : Azu::Sim::Result
      run(seed, faults) do |sim|
        SimSpec.counter = 0
        sim.concurrently(sim.clients(5, APP), times: 2) do |client, _|
          seen = SimSpec.counter
          sim.note client.get("/slow").body
          SimSpec.counter = seen + 1
        end
      end
    end
  end

  describe Azu::Sim do
    before_each { Azu::Sim.reset }

    it "gives one seed the same timeline every time, and another seed another" do
      first = SimSpec.lost_update(42_u64)
      second = SimSpec.lost_update(42_u64)
      other = SimSpec.lost_update(43_u64)

      first.ok?.should be_true
      first.trace.digest.should eq second.trace.digest
      first.trace.first_difference(second.trace).should be_nil
      first.trace.digest.should_not eq other.trace.digest
      first.trace.events.count { |event| event.kind == "http.response" }.should eq 10
    end

    it "derives ids, tokens and the wall clock from the seed" do
      bodies = SimSpec.lost_update(7_u64).trace.events.select { |event| event.kind == "note" }.map(&.detail)
      bodies.should eq SimSpec.lost_update(7_u64).trace.events.select { |event| event.kind == "note" }.map(&.detail)
      bodies.uniq.size.should eq bodies.size
      bodies.first.should match(/at=17672\d+/) # 2026-01-01, where every universe starts
    end

    it "lets a month pass without waiting for it" do
      woke = [] of Time
      started = Time.instant
      result = SimSpec.run(1_u64) do |sim|
        spawn { sleep 10.days; woke << Time.utc }
        sim.advance 30.days
        woke << Time.utc
      end
      (Time.instant - started).should be < 5.seconds
      result.ok?.should be_true
      result.virtual_time_ms.should eq 30.days.total_milliseconds.to_i64
      woke.should eq [Azu::Sim::World::EPOCH + 10.days, Azu::Sim::World::EPOCH + 30.days]
    end

    it "leaves the real clock and random source alone outside a universe" do
      SimSpec.lost_update(1_u64)
      (Time.utc - Time.utc(2026, 6, 1)).should be > Time::Span.zero
      Random::Secure.hex(8).should_not eq Random::Secure.hex(8)
      Azu::Sim.world?.should be_nil
    end

    it "wakes select timeouts on virtual time" do
      result = SimSpec.run(3_u64) do |sim|
        channel = Channel(Int32).new
        select
        when channel.receive
          sim.note "received"
        when timeout(2.hours)
          sim.note "timed out at #{Time.utc}"
        end
      end
      result.ok?.should be_true
      result.trace.events.last.detail.should eq "timed out at #{Azu::Sim::World::EPOCH + 2.hours}"
    end

    it "reports an invariant that stops holding, with the seed that replays it" do
      Azu::Sim.invariant("Counter#no_lost_update") do
        responses = Azu::Sim.world.trace.events.count { |event| event.kind == "note" }
        SimSpec.counter >= responses - 4 || "#{responses} increments, counter at #{SimSpec.counter}"
      end
      failing = (1_u64..50_u64).map { |seed| SimSpec.lost_update(seed) }.find { |result| !result.ok? }.not_nil!

      failing.status.should eq "INVARIANT_VIOLATION"
      failing.invariant.should eq "Counter#no_lost_update"
      failing.repro_cmd.should contain "--replay #{failing.seed_text}"
      again = SimSpec.lost_update(failing.seed)
      again.status.should eq "INVARIANT_VIOLATION"
      again.trace.digest.should eq failing.trace.digest
    end

    it "reports what never becomes true" do
      Azu::Sim.eventually("Counter#all_counted", within: 1.minute) { SimSpec.counter == 10 }
      results = (1_u64..20_u64).map { |seed| SimSpec.lost_update(seed) }
      results.count(&.ok?).should be < 20
      results.reject(&.ok?).first.message.to_s.should contain "still not true"
    end

    it "fails a universe on a server error no fault explains, on an escaped exception and on a deadlock" do
      error = SimSpec.run(1_u64) { |sim| sim.client(SimSpec::APP).get "/boom" }
      error.status.should eq "INVARIANT_VIOLATION"
      error.invariant.should eq "Azu::Sim::NoServerErrors"

      escaped = SimSpec.run(1_u64) { |_| raise ArgumentError.new("no") }
      escaped.status.should eq "UNHANDLED_EXCEPTION"
      escaped.invariant.should eq "ArgumentError"

      stuck = SimSpec.run(1_u64) { |_| Channel(Nil).new.receive }
      stuck.status.should eq "DEADLOCK"
    end

    # `settle` asks the lock probe while a task waits on the outside, and the probe is a round trip: the reply that
    # ends the wait can arrive in the same moment as the probe's own, let the task end and wake the scenario
    # (`Channel#receive`, which the world does not track) behind the driver in the run queue. The world must look
    # again (`World#moment`) rather than call that a DEADLOCK. Here the probe writes the byte the task waits for and
    # gives up the thread once, so both wake together, the task first: Crystal 1.22's event loop handles I/O before
    # due timers. Recheck that this fails without the fix when the Crystal floor moves.
    it "does not call a universe stuck when a task woke while the lock probe was out" do
      reader, writer = IO.pipe
      writer.sync = true
      sent = false
      hooks = Azu::Sim.universe_start_hooks.size
      Azu::Sim.on_universe_start do |world|
        world.lock_probe = -> do
          unless sent
            sent = true
            writer.write_byte(1_u8)
            Azu::Sim.real_sleep(1.microsecond)
          end
          0
        end
      end

      result = SimSpec.run(1_u64) { |sim| sim.concurrently(1) { |_| reader.read_byte } }
      result.status.should eq "OK"
      sent.should be_true
    ensure
      Azu::Sim.universe_start_hooks.pop if hooks && Azu::Sim.universe_start_hooks.size > hooks
      reader.try(&.close)
      writer.try(&.close)
    end

    it "injects network faults from their own stream" do
      faults = Azu::Sim::Faults.parse("network,duplicate,clock-skew", rate: 0.3)
      result = SimSpec.lost_update(9_u64, faults)
      kinds = result.trace.events.select { |event| event.kind == "fault" }.map(&.detail.split(':').first)
      kinds.should contain "network"
      kinds.should contain "duplicate"
      result.trace.digest.should eq SimSpec.lost_update(9_u64, faults).trace.digest
      result.repro_cmd.should contain "--faults clock-skew,duplicate,network"

      expect_raises(Azu::Sim::Faults::Unknown, /unknown fault gremlins/) { Azu::Sim::Faults.parse("gremlins") }
    end

    it "refuses to serve" do
      expect_raises(Exception, /-Dazu_sim and cannot serve/) { Azu::App.new.start }
    end
  end

  describe Azu::Sim::CLI do
    before_each do
      Azu::Sim.reset
      Azu::Sim.scenario("counter") do |sim|
        SimSpec.counter = 0
        sim.concurrently(sim.clients(5, SimSpec::APP), times: 2) do |client, _|
          seen = SimSpec.counter
          client.get("/slow")
          SimSpec.counter = seen + 1
        end
      end
    end

    it "answers 0 and one JSON document when every universe is green" do
      output = IO::Memory.new
      Azu::Sim::CLI.new(%w[--seeds 5 --seed 1 --json], output).run.should eq 0
      report = JSON.parse(output.to_s)
      report["status"].should eq "OK"
      report["universes"].should eq 5
    end

    it "answers 1 with the failing seed, and replays it with the timeline" do
      Azu::Sim.eventually("all counted", within: 1.second) { SimSpec.counter == 10 }
      output = IO::Memory.new
      Azu::Sim::CLI.new(%w[--seeds 30 --seed 1 --json], output).run.should eq 1
      report = JSON.parse(output.to_s)
      report["status"].should eq "INVARIANT_VIOLATION"
      report["invariant"].should eq "all counted"
      report["repro_cmd"].as_s.should contain "--replay #{report["seed"]}"

      replay = IO::Memory.new
      Azu::Sim::CLI.new(["--replay", report["seed"].as_s, "--trace-json"], replay).run.should eq 1
      trace = JSON.parse(replay.to_s)
      trace["seed"].should eq report["seed"]
      trace["trace"].as_a.map(&.["kind"].as_s).should contain "http.request"
      trace["trace"].as_a.last["kind"].should eq "failure"
    end

    it "answers 2 for a call it does not understand" do
      err = IO::Memory.new
      Azu::Sim::CLI.new(%w[--seeds many], IO::Memory.new, err).run.should eq 2
      Azu::Sim::CLI.new(%w[--faults gremlins], IO::Memory.new, err).run.should eq 2
      Azu::Sim::CLI.new(%w[--trace-json], IO::Memory.new, err).run.should eq 2
      err.to_s.should contain "--seeds takes a positive number"
    end
  end

  describe Azu::Sim::SQLite do
    before_each { Azu::Sim.reset }

    it "gives every universe an empty database, traces statements and makes writers wait" do
      database = DB.open(Azu::Sim::SQLite.url)
      Azu::Sim.setup do
        database.exec("CREATE TABLE counters (id INTEGER PRIMARY KEY, value INTEGER NOT NULL)")
        database.exec("INSERT INTO counters (id, value) VALUES (1, 0)")
      end
      Azu::Sim.invariant("one row") { database.scalar("SELECT COUNT(*) FROM counters") == 1 }

      body = ->(sim : Azu::Sim::Context) do
        sim.concurrently(4) do |_|
          database.transaction do |tx|
            tx.connection.exec("UPDATE counters SET value = value + 1 WHERE id = ?", 1)
            sleep 3.milliseconds
          end
        end
        sim.note "value=#{database.scalar("SELECT value FROM counters WHERE id = 1")}"
      end

      first = SimSpec.run(5_u64, &body)
      second = SimSpec.run(5_u64, &body)
      database.close

      first.status.should eq "OK"
      first.trace.events.last.detail.should eq "value=4"
      first.trace.events.map(&.kind).should contain "sql.lock_wait"
      first.trace.events.map(&.detail).should contain "UPDATE counters SET value = value + 1 WHERE id = ?  [1]"
      first.trace.digest.should eq second.trace.digest
    end

    it "fails statements with the database faults" do
      database = DB.open(Azu::Sim::SQLite.url)
      Azu::Sim.setup { database.exec("CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT)") }
      errors = [] of String
      result = SimSpec.run(11_u64, Azu::Sim::Faults.parse("db-deadlock", rate: 0.5)) do |sim|
        20.times do |index|
          database.transaction { |tx| tx.connection.exec("INSERT INTO notes (body) VALUES (?)", "note #{index}") }
        rescue ex : Azu::Sim::SQLite::Deadlock
          errors << ex.message.to_s
        end
      end
      database.close

      result.message.should be_nil
      errors.should_not be_empty
      errors.first.should contain "deadlock detected (injected by azu sim)"
    end
  end
{% end %}
{% if flag?(:azu_sim) %}
  require "../../../src/azu/sim/joobq"

  struct SimSpecJob
    include JoobQ::Job

    class_property ran = [] of {String, Time}
    class_property fail_first = 0

    getter note : String

    def initialize(@note : String = "n")
      @queue = "sim_spec"
      @retries = 2
      @max_retries = 2
    end

    def perform
      if SimSpecJob.fail_first > 0
        SimSpecJob.fail_first -= 1
        raise "not yet"
      end
      SimSpecJob.ran << {note, Time.utc}
    end
  end

  JoobQ.configure { queue "sim_spec", 1, SimSpecJob }

  describe Azu::Sim::Jobs do
    before_each do
      Azu::Sim.reset
      SimSpecJob.ran.clear
      SimSpecJob.fail_first = 0
    end

    it "runs enqueued and delayed jobs on virtual time" do
      Azu::Sim.eventually("jobs end", within: 2.days) { Azu::Sim::Jobs.settled? }
      result = SimSpec.run(4_u64) do |_|
        SimSpecJob.enqueue(note: "now")
        SimSpecJob.delay(for: 1.day, note: "tomorrow")
      end

      result.message.should be_nil
      SimSpecJob.ran.map(&.[0]).should eq %w[now tomorrow]
      (SimSpecJob.ran[1][1] - Azu::Sim::World::EPOCH).should be >= 1.day
      Azu::Sim::Jobs.completed.size.should eq 2
      result.trace.events.map(&.kind).should contain "job.scheduled"
    end

    it "retries a failing job with backoff, and lets a job die when its retries are spent" do
      Azu::Sim.eventually("jobs end", within: 1.day) { Azu::Sim::Jobs.settled? }
      SimSpecJob.fail_first = 2
      retried = SimSpec.run(4_u64) { |_| SimSpecJob.enqueue(note: "third time") }
      retried.message.should be_nil
      Azu::Sim::Jobs.completed.first.attempts.should eq 3
      retried.trace.events.count { |event| event.kind == "job.retrying" }.should eq 2

      SimSpecJob.ran.clear
      SimSpecJob.fail_first = 5
      SimSpec.run(4_u64) { |_| SimSpecJob.enqueue(note: "never") }
      Azu::Sim::Jobs.dead.size.should eq 1
      Azu::Sim::Jobs.dead.first.error.to_s.should contain "not yet"
      SimSpecJob.ran.should be_empty
    end

    it "runs a job again when the worker crashes or the job is delivered twice" do
      Azu::Sim.eventually("jobs end", within: 1.day) { Azu::Sim::Jobs.settled? }
      faults = Azu::Sim::Faults.parse("job-crash,duplicate", rate: 0.4)
      results = (1_u64..10_u64).map do |seed|
        SimSpecJob.ran.clear
        result = SimSpec.run(seed, faults) { |_| 5.times { |index| SimSpecJob.enqueue(note: "job #{index}") } }
        result.message.should be_nil
        SimSpecJob.ran.map(&.[0]).uniq.size.should eq 5 # every job ran at least once
        SimSpecJob.ran.size
      end
      results.max.should be > 5 # and in some universe one ran twice
    end
  end
{% end %}
{% if flag?(:azu_sim) %}
  describe Azu::Sim::MCPServer do
    before_each do
      Azu::Sim.reset
      Azu::Sim.scenario("counter") do |sim|
        SimSpec.counter = 0
        sim.concurrently(sim.clients(5, SimSpec::APP), times: 2) do |client, _|
          seen = SimSpec.counter
          client.get("/slow")
          SimSpec.counter = seen + 1
        end
      end
      Azu::Sim.eventually("all counted", within: 1.second) { SimSpec.counter == 10 }
    end

    it "speaks MCP over lines: initialize, tools/list, and nothing for a notification" do
      server = Azu::Sim::MCPServer.new
      hello = JSON.parse(server.handle(%({"jsonrpc":"2.0","id":1,"method":"initialize","params":{}})).not_nil!)
      hello["result"]["serverInfo"]["name"].should eq "azu-sim"
      server.handle(%({"jsonrpc":"2.0","method":"notifications/initialized"})).should be_nil
      tools = JSON.parse(server.handle(%({"jsonrpc":"2.0","id":2,"method":"tools/list"})).not_nil!)
      tools["result"]["tools"].as_a.map(&.["name"]).should eq %w[sim_run sim_replay sim_list]
      JSON.parse(server.handle("{nope").not_nil!)["error"]["code"].should eq -32700
      JSON.parse(server.handle(%({"jsonrpc":"2.0","id":3,"method":"resources/list"})).not_nil!)["error"]["code"].should eq -32601
    end

    it "finds a failing seed with sim_run and hands out its timeline with sim_replay" do
      input = IO::Memory.new(%({"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"sim_run","arguments":{"seeds":30,"seed":"1"}}}\n))
      output = IO::Memory.new
      Azu::Sim::MCPServer.new(input, output).run.should eq 0
      report = JSON.parse(output.to_s)["result"]["structuredContent"]
      report["status"].should eq "INVARIANT_VIOLATION"

      server = Azu::Sim::MCPServer.new
      call = {jsonrpc: "2.0", id: 2, method: "tools/call", params: {name: "sim_replay", arguments: {seed: report["seed"], kinds: ["http.response", "failure"], limit: 3}}}
      replay = JSON.parse(server.handle(call.to_json).not_nil!)["result"]
      replay["isError"].should be_false
      page = replay["structuredContent"]
      page["report"]["seed"].should eq report["seed"]
      page["matching_events"].should eq 11
      page["events"].as_a.map(&.["kind"]).should eq %w[http.response http.response failure]
      JSON.parse(replay["content"][0]["text"].as_s).should eq page

      bad = JSON.parse(server.handle(%({"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"sim_replay","arguments":{"seed":"x"}}})).not_nil!)
      bad["result"]["isError"].should be_true
    end
  end
{% end %}
{% if flag?(:azu_sim) %}
  module SimSpec
    struct Stock
      include Azu::Routable

      class_property left = 1

      # Oversells when two requests check before either has taken the item.
      def call(context : HTTP::Server::Context)
        raise "oversold" if Stock.left <= 0 && context.request.query_params["strict"]?
        available = Stock.left > 0
        sleep 2.milliseconds
        Stock.left -= 1 if available
        raise "stock is negative" if Stock.left < 0
        context.response << (available ? "yours" : "sold out")
      end
    end

    BUNDLE_APP = Azu::App.new.tap do |app|
      app.config.env = Azu::Environment::Test
      app.routes { post "/buy", Stock }
    end
  end

  describe Azu::Sim::BundleReplay do
    before_each do
      Azu::Sim.reset
      Azu::Sim.setup { SimSpec::Stock.left = 1 }
      Azu::Sim.replay_client { |sim, _| sim.client(SimSpec::BUNDLE_APP) }
    end

    it "replays the recorded inputs at their recorded times, and many universes around them" do
      inputs = [
        Azu::FlightRecorder::Input.new("http", Time.utc(2026, 5, 1, 9, 0, 0), "POST", "/buy", {"Authorization" => "[FILTERED]", "X-Tenant" => "acme"}, request_id: "req-a"),
        Azu::FlightRecorder::Input.new("http", Time.utc(2026, 5, 1, 9, 0, 0, nanosecond: 30_000_000), "POST", "/buy", request_id: "req-b"),
      ]
      path = File.join(Dir.tempdir, "azu_sim_bundle_#{Process.pid}.json")
      File.write(path, Azu::FlightRecorder::Bundle.new("RuntimeError", "stock is negative", "req-b", inputs).to_json)
      begin
        # As recorded (30 ms apart) the second buyer is told it is sold out
        exact = IO::Memory.new
        Azu::Sim::CLI.new(["--replay-bundle", path, "--trace-json"], exact).run.should eq 0
        trace = JSON.parse(exact.to_s)["trace"].as_a
        trace.select { |event| event["kind"] == "http.request" }.map(&.["request_id"]).should eq %w[req-a req-b]

        # Moved by up to 40 ms either way, some universe has them overlap: the production failure
        output = IO::Memory.new
        Azu::Sim::CLI.new(["--replay-bundle", path, "--seeds", "200", "--seed", "1", "--jitter", "40", "--json"], output).run.should eq 1
        report = JSON.parse(output.to_s)
        report["invariant"].should eq "Azu::Sim::NoServerErrors"
        report["message"].as_s.should contain "stock is negative"
        report["repro_cmd"].as_s.should contain "--replay #{report["seed"]} --replay-bundle #{path} --jitter 40"

        again = IO::Memory.new
        Azu::Sim::CLI.new(["--replay", report["seed"].as_s, "--replay-bundle", path, "--jitter", "40", "--json"], again).run.should eq 1
        JSON.parse(again.to_s)["trace_digest"].should_not be_nil

        Azu::Sim::CLI.new(["--replay-bundle", "/nope.json"], IO::Memory.new, IO::Memory.new).run.should eq 2
      ensure
        File.delete?(path)
        Azu::Sim.repro_options = ""
      end
    end
  end
{% end %}
