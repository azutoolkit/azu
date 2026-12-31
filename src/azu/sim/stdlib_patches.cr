# Reopens the Crystal standard library so that, while an `Azu::Sim::World` is running, time, randomness,
# sleeping and spawning belong to that world. Every shard underneath an app (cql, joobq, session, authly)
# reads `Time.utc`, `Random::Secure` and `sleep` directly, so this is the one place that reaches all of them.
#
# Outside a running world each reopening calls the original. The file is only compiled with `-Dazu_sim`
# (`sim.cr` refuses otherwise), so a production binary has none of it.
#
# Written against Crystal 1.22. `spec/azu/sim/sim_spec.cr` pins each reopening: run it before
# moving the Crystal floor.

class Fiber
  # :nodoc:
  #
  # How many `Azu::Sim.real_random` blocks this fiber is inside.
  property azu_sim_real_random : Int32 = 0

  # Counted so the simulator can tell when nothing is left to run (`World#settle`).
  def enqueue : Nil
    Azu::Sim.enqueues &+= 1
    previous_def
  end

  def self.yield : Nil
    if (world = Azu::Sim.world?) && !world.driver?
      world.yield_now
    else
      previous_def
    end
  end
end

struct Time
  def self.local(location : Location = Location.local) : Time
    if world = Azu::Sim.world?
      seconds, nanoseconds = world.wall_clock
      new(seconds: seconds, nanoseconds: nanoseconds, location: location)
    else
      previous_def
    end
  end

  def self.instant : Time::Instant
    if world = Azu::Sim.world?
      nanoseconds = world.monotonic_nanoseconds
      Time::Instant.new(seconds: nanoseconds // 1_000_000_000, nanoseconds: (nanoseconds % 1_000_000_000).to_i32)
    else
      previous_def
    end
  end

  def self.monotonic : Time::Span
    if world = Azu::Sim.world?
      Time::Span.new(nanoseconds: world.monotonic_nanoseconds)
    else
      previous_def
    end
  end
end

# Behind `Random::Secure`, and so behind `UUID.random`, `Random::Secure.hex` and every token a shard makes. A
# fiber outside the universe (a cache's cleanup loop, a client's reconnect) draws real randomness: it wakes at
# moments only real time decides, so a draw from the universe would move every draw after it.
module Crystal::System::Random
  def self.random_bytes(buffer : Bytes) : Nil
    if world = Azu::Sim.drawing_world?
      world.random.random_bytes(buffer)
    else
      previous_def
    end
  end

  def self.next_u : UInt8
    if world = Azu::Sim.drawing_world?
      world.random.rand(UInt8)
    else
      previous_def
    end
  end
end

# Behind `rand`, `Random.rand`, and `shuffle` and `sample` without a generator (crystal-db names its savepoints
# with one). The thread's own generator is shared with fibers outside the universe, so a task gets the universe's.
module Random
  def self.thread_default : ::Random::PCG32
    if world = Azu::Sim.drawing_world?
      world.default_random
    else
      previous_def
    end
  end
end

# A fiber the universe does not own (one started before it, like a cache's cleanup loop) sleeps in real time:
# it is outside the universe, as the signal loop is.
def sleep(time : Time::Span) : Nil
  if (world = Azu::Sim.world?) && world.owns?(Fiber.current) && !(Azu::Sim.real_sleep? && world.driver?)
    world.sleep(time)
  else
    previous_def
  end
end

# Only a task (or the simulator) spawns tasks. Fibers of the runtime stay outside the universe: the signal
# loop, which the first subprocess starts from whatever fiber runs it, and the handler it spawns for every
# SIGCHLD, at a moment only real time decides.
def spawn(*, name : String? = nil, same_thread = false, &block)
  if (world = Azu::Sim.world?) && name != "signal-loop" && world.owns?(Fiber.current)
    world.spawned(name, block)
  else
    previous_def(name: name, &block)
  end
end

# Waits on the outside world (a socket, a pipe, a subprocess) are `World#external`: no other task runs and
# virtual time stands still until they return.
class IO::FileDescriptor
  private def unbuffered_read(slice : Bytes) : Int32
    Azu::Sim.external { previous_def }
  end

  private def unbuffered_write(slice : Bytes) : Nil
    Azu::Sim.external { previous_def }
  end
end

class Socket
  private def unbuffered_read(slice : Bytes) : Int32
    Azu::Sim.external { previous_def }
  end

  private def unbuffered_write(slice : Bytes) : Nil
    Azu::Sim.external { previous_def }
  end

  def connect(addr, timeout = nil, &)
    Azu::Sim.external { previous_def { |error| yield error } }
  end
end

class Process
  def wait : Process::Status
    Azu::Sim.external { previous_def }
  end
end

class Fiber
  # A blocking call the scheduler hands its thread over for (getaddrinfo, flock): other fibers, the
  # simulator's among them, would run while it blocks.
  def self.syscall(&)
    Azu::Sim.external { previous_def { yield } }
  end
end

class Channel(T)
  # `select ... when timeout(span)`: the wait is a timer of the world, not of the event loop.
  class TimeoutAction
    @azu_sim_timer : UInt64?

    def wait(context : SelectContext(Nil)) : Nil
      if world = Azu::Sim.world?
        @select_context = context
        fiber = Fiber.current
        @azu_sim_timer = world.timer(@timeout) { time_expired(fiber) }
      else
        previous_def
      end
    end

    def unwait_impl(context : SelectContext(Nil))
      if id = @azu_sim_timer
        @azu_sim_timer = nil
        Azu::Sim.world?.try(&.cancel_timer(id))
      else
        previous_def
      end
    end
  end
end

module Azu::Clock
  class System < Source
    {% if flag?(:linux) %}
      # The coarse clock is read from the kernel directly; in a world it follows the virtual one.
      def coarse_nanoseconds : Int64
        if world = Azu::Sim.world?
          world.monotonic_nanoseconds
        else
          previous_def
        end
      end
    {% end %}
  end
end
