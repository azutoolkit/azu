require "option_parser"

module Azu
  module Sim
    # What one universe came to.
    class Result
      getter scenario : String
      getter seed : UInt64
      getter status : String
      getter invariant : String?
      getter message : String?
      getter virtual_time_ms : Int64
      getter faults : Faults
      getter trace : Trace
      getter leaked : Int32
      getter real : ::Time::Span
      # Of `real`, the time spent waiting on the outside world (a database server, subprocesses).
      getter external : ::Time::Span

      def initialize(@scenario, @seed, @status, @invariant, @message, @virtual_time_ms, @faults, @trace, @leaked, @real,
                     @external = ::Time::Span.zero)
      end

      def ok? : Bool
        @status == "OK"
      end

      def seed_text : String
        Sim.format_seed(@seed)
      end

      # The command that runs this universe again.
      def repro_cmd : String
        String.build do |io|
          io << Sim.command << " --replay " << seed_text
          io << Sim.repro_options
          io << " --scenario " << Process.quote(@scenario) if Sim.scenarios.size > 1 && Sim.repro_options.empty?
          io << " --faults " << @faults << " --fault-rate " << @faults.rate if @faults.active?
        end
      end

      def to_json(json : JSON::Builder, *, trace : Bool = false) : Nil
        json.object do
          json.field "status", @status
          json.field "seed", seed_text
          json.field "scenario", @scenario
          json.field "invariant", @invariant if @invariant
          json.field "message", @message if @message
          json.field "virtual_time_ms", @virtual_time_ms
          json.field "events", @trace.size
          json.field "faults", @faults.kinds.to_a.sort!
          json.field "trace_digest", @trace.digest
          json.field "leaked_fibers", @leaked if @leaked > 0
          json.field "external_ms", @external.total_milliseconds.round.to_i64 if @external > ::Time::Span.zero
          json.field "repro_cmd", repro_cmd
          json.field "trace", @trace if trace
        end
      end
    end

    # What a run over many seeds came to.
    record Exploration, failures : Array(Result), universes : Int32, virtual_ms : Int64, real : ::Time::Span, base : UInt64, faults : Faults do
      def ok? : Bool
        failures.empty?
      end

      # A failing run names the first failing universe; a green one the totals.
      def to_json(json : JSON::Builder) : Nil
        json.object do
          first = failures.first?
          json.field "status", first.try(&.status) || "OK"
          if first
            json.field "seed", first.seed_text
            json.field "scenario", first.scenario
            json.field "invariant", first.invariant
            json.field "message", first.message
            json.field "virtual_time_ms", first.virtual_time_ms
            json.field "repro_cmd", first.repro_cmd
          end
          json.field "universes", universes
          json.field "first_seed", Sim.format_seed(base)
          json.field "faults", faults.kinds.to_a.sort!
          json.field "total_virtual_time_ms", virtual_ms
          json.field "real_time_ms", real.total_milliseconds.round.to_i64
          if failures.size > 1
            json.field "failures" do
              json.array { failures.each(&.to_json(json)) }
            end
          end
        end
      end
    end

    # Runs universes: one seed, or many until one fails.
    class Runner
      property faults : Faults
      property max_events : Int32
      # Check the invariants after every Nth step (1: after every step).
      property check_every : Int32

      def initialize(@faults : Faults = Faults.new, @max_events : Int32 = 2_000_000, @check_every : Int32 = 1)
      end

      # One universe of *scenario* for *seed*.
      def run(scenario : Scenario, seed : UInt64) : Result
        started = ::Time.instant
        world = World.new(seed, @faults)
        world.max_events = @max_events
        steps = 0
        world.on_step = -> do
          steps += 1
          check_invariants(world) if steps % @check_every == 0
        end
        world.on_quiescent = -> { settle(world) }
        world.run do |running|
          context = Context.new(running)
          running.atomic do
            Sim.universe_start_hooks.each(&.call(running))
            Sim.setups.each(&.call(context))
          end
          scenario.block.call(context)
        end
        Sim.universe_end_hooks.each(&.call(world))
        failure = world.failure
        Result.new(scenario.name, seed, failure.try(&.status) || "OK", failure.try(&.name), failure.try(&.message),
          world.now_us // 1_000, @faults, world.trace, world.leaked, ::Time.instant - started,
          ::Time::Span.new(nanoseconds: world.external_ns))
      end

      # *seeds* universes of each scenario, starting at *base*; stops at the first failure unless *keep_going*.
      # The block is given each failure as it is found.
      def explore(scenarios : Array(Scenario), seeds : Int32, base : UInt64, keep_going : Bool = false, & : Result ->) : Exploration
        started = ::Time.instant
        failures = [] of Result
        universes = 0
        virtual_ms = 0_i64
        scenarios.each do |scenario|
          seeds.times do |index|
            break if !failures.empty? && !keep_going
            result = run(scenario, Sim.derive_seed(base, index))
            universes += 1
            virtual_ms += result.virtual_time_ms
            next if result.ok?
            failures << verified(scenario, result)
            yield failures.last
          end
        end
        Exploration.new(failures, universes, virtual_ms, ::Time.instant - started, base, @faults)
      end

      def explore(scenarios : Array(Scenario), seeds : Int32, base : UInt64, keep_going : Bool = false) : Exploration
        explore(scenarios, seeds, base, keep_going) { }
      end

      # A failing result is run once more: a seed that does not reproduce is reported as what it is.
      def verified(scenario : Scenario, result : Result) : Result
        again = run(scenario, result.seed)
        return result if again.trace.digest == result.trace.digest
        position = result.trace.first_difference(again.trace) || 0
        first = result.trace.events[position]?.try(&.to_s) || "(end of the trace)"
        second = again.trace.events[position]?.try(&.to_s) || "(end of the trace)"
        Result.new(scenario.name, result.seed, "NONDETERMINISM", "Azu::Sim::Determinism",
          "two runs of this seed differ from event #{position}: `#{first}` then `#{second}`. Something outside the simulator " \
          "decides the order (real I/O, a thread, state kept between universes); the original failure was " \
          "#{result.status} #{result.invariant}: #{result.message}",
          result.virtual_time_ms, result.faults, result.trace, result.leaked, result.real, result.external)
      end

      private def check_invariants(world : World) : Nil
        Sim.invariants.each do |invariant|
          break if world.failed?
          verdict = begin
            invariant.block.call
          rescue ex
            "#{ex.class}: #{ex.message}"
          end
          case verdict
          when false  then world.fail("INVARIANT_VIOLATION", invariant.name, "the invariant does not hold")
          when String then world.fail("INVARIANT_VIOLATION", invariant.name, verdict)
          end
        end
      end

      # After the scenario: the invariants once more, then what must become true in time.
      private def settle(world : World) : Nil
        world.atomic { check_invariants(world) }
        Sim.eventuals.each do |eventual|
          break if world.failed?
          held = world.advance_until(eventual.within) { eventual.block.call }
          next if held || world.failed?
          world.fail("INVARIANT_VIOLATION", eventual.name, "still not true #{eventual.within} after the scenario finished")
        end
      end
    end

    # The command line of a simulation binary (`Azu::Sim.main`).
    class CLI
      private class Usage < Exception
      end

      @seeds = 100
      @seeds_given = false
      @bundle : String? = nil
      @jitter : Int32? = nil
      @seed_base : UInt64? = nil
      @replay : UInt64? = nil
      @faults = [] of String
      @chaos = false
      @rate = 0.05
      @json = false
      @trace_json = false
      @scenario : String? = nil
      @max_events = 2_000_000
      @check_every = 1
      @keep_going = false
      @log : String? = nil
      @list = false
      @mcp = false

      def initialize(@args : Array(String), @out : IO = STDOUT, @err : IO = STDERR)
      end

      # 0: every universe green. 1: a universe failed. 2: the call was wrong and nothing ran.
      def run : Int32
        parse
        return list if @list
        return MCPServer.new.run if @mcp
        configure_logging
        scenarios = selected
        runner = Runner.new(@chaos ? Faults.all(@rate) : Faults.new(@faults, @rate), @max_events, @check_every)
        if seed = @replay
          replay(runner, scenarios, seed)
        else
          explore(runner, scenarios)
        end
      rescue ex : Usage | Faults::Unknown | OptionParser::Exception
        @err.puts "azu sim: #{ex.message}"
        2
      end

      private def parse : Nil
        OptionParser.parse(@args.dup) do |parser|
          parser.banner = "Usage: #{Sim.command} [options]"
          parser.on("--seeds N", "Universes to run per scenario (default 100)") { |value| @seeds = positive(value, "--seeds"); @seeds_given = true }
          parser.on("--seed SEED", "First seed; the others follow from it (default: random, printed)") { |value| @seed_base = Sim.parse_seed(value) || raise(Usage.new("--seed takes a number or 0x hex, not #{value.inspect}")) }
          parser.on("--replay SEED", "Run exactly this universe again") { |value| @replay = Sim.parse_seed(value) || raise(Usage.new("--replay takes a number or 0x hex, not #{value.inspect}")) }
          parser.on("--scenario NAME", "Only this scenario") { |value| @scenario = value }
          parser.on("--faults LIST", "Faults to inject: #{Faults::KINDS.keys.join(",")}") { |value| @faults = value.split(',').map(&.strip).reject(&.empty?) }
          parser.on("--chaos", "Inject every kind of fault") { @chaos = true }
          parser.on("--fault-rate RATE", "Chance of an enabled fault where it can happen (default 0.05)") { |value| @rate = value.to_f? || raise(Usage.new("--fault-rate takes a number between 0 and 1")) }
          parser.on("--replay-bundle FILE", "Replay a Flight Recorder bundle; with --seeds, in many universes around it") { |value| @bundle = value }
          parser.on("--jitter MS", "With --replay-bundle: move each input by up to this much (default 50 with --seeds, else 0)") { |value| @jitter = value.to_i? || raise(Usage.new("--jitter takes milliseconds")) }
          parser.on("--json", "One JSON document on stdout") { @json = true }
          parser.on("--trace-json", "With --replay: the JSON document carries the whole timeline") { @trace_json = @json = true }
          parser.on("--keep-going", "Do not stop at the first failing seed") { @keep_going = true }
          parser.on("--max-events N", "Fail a universe after this many events (default 2000000)") { |value| @max_events = positive(value, "--max-events") }
          parser.on("--check-every N", "Check invariants after every Nth step (default 1)") { |value| @check_every = positive(value, "--check-every") }
          parser.on("--log LEVEL", "Show the app's log from this level (default: off)") { |value| @log = value }
          parser.on("--list", "List scenarios, invariants and faults") { @list = true }
          parser.on("--mcp", "Serve the simulator to a coding agent as MCP tools over stdin and stdout") { @mcp = true }
          parser.on("-h", "--help", "Show this help") { @out.puts parser; @list = true; @help = true }
          parser.invalid_option { |flag| raise Usage.new("unknown option #{flag} (--help lists them)") }
          parser.missing_option { |flag| raise Usage.new("#{flag} needs a value") }
          parser.unknown_args { |rest| raise Usage.new("unexpected argument #{rest.first}") unless rest.empty? }
        end
        # A bundle alone is one universe with the recorded timing
        @replay ||= 0_u64 if @bundle && !@seeds_given
        raise Usage.new("--trace-json goes with --replay or --replay-bundle") if @trace_json && @replay.nil?
      end

      @help = false

      private def positive(value : String, flag : String) : Int32
        number = value.to_i?
        raise Usage.new("#{flag} takes a positive number, not #{value.inspect}") unless number && number > 0
        number
      end

      private def list : Int32
        return 0 if @help
        if @json
          {scenarios: Sim.scenarios.map(&.name), invariants: Sim.invariants.map(&.name), eventually: Sim.eventuals.map(&.name), faults: Faults::KINDS}.to_json(@out)
          @out.puts
        else
          @out.puts "Scenarios:  #{Sim.scenarios.map(&.name).join(", ")}"
          @out.puts "Invariants: #{(Sim.invariants.map(&.name) + Sim.eventuals.map(&.name)).join(", ")}"
          @out.puts "Faults:"
          Faults::KINDS.each { |name, text| @out.puts "  #{name.ljust(14)} #{text}" }
        end
        0
      end

      private def configure_logging : Nil
        if level = @log
          severity = ::Log::Severity.parse?(level) || raise(Usage.new("--log takes trace, debug, info, notice, warn, error or fatal"))
          ::Log.setup(severity, ::Log::IOBackend.new(@err, dispatcher: :sync))
        else
          ::Log.setup { } # no backend at all: a shard that raises the level of its own logger stays quiet too
        end
      end

      private def selected : Array(Scenario)
        if path = @bundle
          raise Usage.new("no such bundle: #{path}") unless File.file?(path)
          bundle = begin
            FlightRecorder::Bundle.read(path)
          rescue ex : JSON::ParseException | JSON::SerializableError | ArgumentError
            raise Usage.new("#{path} is not a replay bundle: #{ex.message}")
          end
          jitter = @jitter || (@seeds_given ? 50 : 0)
          Sim.repro_options = " --replay-bundle #{Process.quote(path)}#{" --jitter #{jitter}" if jitter > 0}"
          return [BundleReplay.scenario(bundle, jitter.milliseconds)]
        end
        raise Usage.new("no scenario is defined: call Azu::Sim.scenario before Azu::Sim.main") if Sim.scenarios.empty?
        return Sim.scenarios unless name = @scenario
        found = Sim.scenarios.select { |scenario| scenario.name == name }
        raise Usage.new("no scenario named #{name.inspect}; there are: #{Sim.scenarios.map(&.name).join(", ")}") if found.empty?
        found
      end

      private def replay(runner : Runner, scenarios : Array(Scenario), seed : UInt64) : Int32
        raise Usage.new("--replay needs --scenario here; there are: #{scenarios.map(&.name).join(", ")}") if scenarios.size > 1
        result = runner.run(scenarios.first, seed)
        result = runner.verified(scenarios.first, result) unless result.ok?
        if @json
          JSON.build(@out) { |json| result.to_json(json, trace: @trace_json) }
          @out.puts
        else
          result.trace.events.each { |event| @out.puts "#{(event.at_us / 1000).format(decimal_places: 3, delimiter: "").rjust(12)} ms  task #{event.task.to_s.ljust(3)} #{event.kind.ljust(14)} #{event.detail}" }
          @out.puts
          describe(result)
        end
        result.ok? ? 0 : 1
      end

      private def explore(runner : Runner, scenarios : Array(Scenario)) : Int32
        run = runner.explore(scenarios, @seeds, @seed_base || Sim.real_random_seed, @keep_going) { |failure| describe(failure) unless @json }
        if @json
          run.to_json(@out)
          @out.puts
        elsif run.ok?
          @out.puts "OK: #{run.universes} universes, #{run.virtual_ms // 1000} s of virtual time in #{run.real.total_seconds.round(2)} s (first seed #{Sim.format_seed(run.base)}#{", faults #{runner.faults}" if runner.faults.active?})"
        end
        run.ok? ? 0 : 1
      end

      private def describe(result : Result) : Nil
        if result.ok?
          @out.puts "OK: seed #{result.seed_text}, #{result.trace.size} events, #{result.virtual_time_ms} ms of virtual time"
          return
        end
        @out.puts "#{result.status}  #{result.invariant}"
        @out.puts "  #{result.message}"
        @out.puts "  scenario #{result.scenario}, seed #{result.seed_text}, at #{result.virtual_time_ms} ms of virtual time, #{result.trace.size} events"
        @out.puts "  replay:  #{result.repro_cmd}"
      end
    end
  end
end
