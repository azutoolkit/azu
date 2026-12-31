{% unless flag?(:azu_sim) %}
  {% raise "azu/sim replaces the clock, the random source and the fiber scheduler of the whole program: compile with -Dazu_sim (crystal run sim/app_sim.cr -Dazu_sim), and never require it from the app itself." %}
{% end %}
{% if flag?(:preview_mt) %}
  {% raise "azu/sim needs a single-threaded build: remove -Dpreview_mt." %}
{% end %}

require "../../azu"
require "../testing/testing"
require "./trace"
require "./faults"
require "./world"
require "./stdlib_patches"
require "./client"
require "./context"
require "./bundle"
require "./runner"
require "./mcp_server"

module Azu
  # Deterministic simulation testing: an app compiled with `-Dazu_sim` runs inside universes whose time,
  # randomness and fiber interleaving all come from one seed, with faults injected and invariants checked after
  # every step. A failure is a seed; the seed replays the same timeline every time.
  #
  # ```
  # require "azu/sim"
  # require "../src/app"
  #
  # Azu::Sim.setup { Ledger.open_accounts }
  #
  # Azu::Sim.scenario "transfers" do |sim|
  #   sim.concurrently(sim.clients(10), times: 20) { |client, _| client.post "/transfers", json: {amount: sim.rand(1..50)} }
  # end
  #
  # Azu::Sim.invariant("Ledger#zero_leakage") { Ledger.sum == 0 }
  #
  # Azu::Sim.main
  # ```
  #
  # See docs/reference/api/sim.md.
  module Sim
    record Scenario, name : String, block : Proc(Context, Nil)
    record Invariant, name : String, block : Proc(Bool | String?)
    record Eventual, name : String, within : ::Time::Span, block : Proc(Bool)

    # :nodoc:
    class_property enqueues = 0_u64
    # :nodoc:
    class_setter world : World?

    class_getter scenarios = [] of Scenario
    class_getter invariants = [] of Invariant
    class_getter eventuals = [] of Eventual
    class_getter setups = [] of Proc(Context, Nil)
    # :nodoc:
    class_getter universe_start_hooks = [] of Proc(World, Nil)
    # :nodoc:
    class_getter universe_end_hooks = [] of Proc(World, Nil)

    # A response of 500 or more that no injected fault explains fails the universe, unless this is on.
    class_property? allow_server_errors = false
    # How the replay command in a report starts.
    class_property command : String = PROGRAM_NAME

    # The universe that is running, if one is.
    def self.world? : World?
      @@world
    end

    def self.world : World
      @@world || raise "no simulated universe is running"
    end

    # Marks the block as a wait on the outside world (see `World#external`). Reads from sockets and pipes,
    # `Process#wait` and blocking system calls (`Fiber.syscall`: DNS lookups, `flock`) are marked already; use this for anything else that blocks on something outside the
    # universe. Outside a universe it just runs the block.
    def self.external(&)
      if world = @@world
        world.external { yield }
      else
        yield
      end
    end

    # Runs the block with the machine's own randomness instead of the universe's. For work whose amount
    # depends on state kept between universes (opening a pooled connection): drawing from the seeded streams
    # there would make a seed play differently after other universes than on its own.
    #
    # Only the calling fiber draws real randomness. The block may wait on the outside world, and what other
    # fibers draw meanwhile must still come from the seed: how long the wait takes is up to real time.
    # A fiber spawned inside the block is another fiber too.
    def self.real_random(&)
      fiber = Fiber.current
      fiber.azu_sim_real_random += 1
      begin
        yield
      ensure
        fiber.azu_sim_real_random -= 1
      end
    end

    # :nodoc:
    def self.real_random? : Bool
      Fiber.current.azu_sim_real_random > 0
    end

    # :nodoc:
    #
    # The universe a draw of randomness comes from: the running one, when a fiber it owns draws outside
    # `real_random`. Otherwise nil, and the draw is real.
    def self.drawing_world? : World?
      world = @@world
      world if world && !real_random? && world.owns?(Fiber.current)
    end

    @@real_sleep = false

    # :nodoc:
    #
    # A sleep in real time, for the simulator while it waits for the outside world.
    def self.real_sleep(span : ::Time::Span) : Nil
      @@real_sleep = true
      ::sleep(span)
    ensure
      @@real_sleep = false
    end

    # :nodoc:
    def self.real_sleep? : Bool
      @@real_sleep
    end

    # A flow to run in every universe.
    def self.scenario(name : String, &block : Context ->) : Nil
      raise ArgumentError.new("scenario #{name.inspect} is defined twice") if @@scenarios.any? { |scenario| scenario.name == name }
      @@scenarios << Scenario.new(name, ->(context : Context) { block.call(context); nil })
    end

    # Runs at the start of every universe, before the scenario and without interleaving: seed data here.
    def self.setup(&block : Context ->) : Nil
      @@setups << ->(context : Context) { block.call(context); nil }
    end

    # Must hold after every step of every universe. The block answers false, or a sentence saying what is
    # wrong, or raises, when it does not.
    def self.invariant(name : String, &block : -> Bool | String?) : Nil
      @@invariants << Invariant.new(name, block)
    end

    # Must become true within *within* of virtual time after the scenario has finished (jobs done, mail sent).
    def self.eventually(name : String, within : ::Time::Span = 1.hour, &block : -> Bool) : Nil
      @@eventuals << Eventual.new(name, within, block)
    end

    # :nodoc:
    def self.on_universe_start(&block : World ->) : Nil
      @@universe_start_hooks << ->(world : World) { block.call(world); nil }
    end

    # :nodoc:
    def self.on_universe_end(&block : World ->) : Nil
      @@universe_end_hooks << ->(world : World) { block.call(world); nil }
    end

    # A scheduling point in the code under test; does nothing outside a universe.
    def self.point(name : String) : Nil
      @@world.try(&.point("point", name))
    end

    # Forgets every scenario, invariant, setup and option (specs of the simulator itself).
    def self.reset : Nil
      @@scenarios.clear
      @@invariants.clear
      @@eventuals.clear
      @@setups.clear
      @@allow_server_errors = false
    end

    # Parses the command line, runs, and exits: 0 green, 1 a universe failed, 2 the call was wrong.
    def self.main(args : Array(String) = ARGV) : NoReturn
      exit CLI.new(args).run
    end

    # The one place the simulator reads real entropy: to choose where a run without a seed starts.
    def self.real_random_seed : UInt64
      ::Random::Secure.rand(UInt64)
    end

    def self.format_seed(seed : UInt64) : String
      "0x#{seed.to_s(16)}"
    end

    def self.parse_seed(text : String) : UInt64?
      text = text.strip.downcase
      text.starts_with?("0x") ? text[2..].to_u64?(16) : text.to_u64?
    end

    # A 500 tells the client nothing: the report the app's Rescuer made says what was raised, and where.
    Instrumentation.on_exception(-> { !@@world.nil? }) do |report|
      where = report.location.try { |frame| " at #{frame.file}:#{frame.line}" }
      @@world.try(&.exception_seen("#{report.exception_class}: #{report.message}#{where}"))
    end

    # Seed number *index* of a run that starts at *base* (SplitMix64), so neighbouring seeds share nothing.
    def self.derive_seed(base : UInt64, index : Int32) : UInt64
      return base if index == 0
      z = base &+ 0x9e3779b97f4a7c15_u64 &* index.to_u64
      z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9_u64
      z = (z ^ (z >> 27)) &* 0x94d049bb133111eb_u64
      z ^ (z >> 31)
    end
  end

  class App
    # A simulation binary serves nobody: its clock and random source are not real.
    def start(handlers : Array(HTTP::Handler)? = nil, *, defaults : Bool = false, signals : Bool = true, teardown : Bool = true) : Nil
      raise "this binary was compiled with -Dazu_sim and cannot serve: drive the app with Azu::Sim.scenario instead of App#start"
    end
  end
end
