require "log"
require "sync/condition_variable"
require "./server_threads"

module Azu
  # :nodoc:
  # The request lines of a server with several threads, on their way to the app's `Log`.
  #
  # `Log` hands every entry to a fiber of its own through a channel. When requests are served on other threads than that
  # fiber's, each line wakes its thread while the channel's spinlock is held, and the other threads spin meanwhile: with
  # four threads that took more than half of the CPU time. Here each thread puts its lines in a lane of its own, and one
  # fiber next to `Log`'s passes on what has gathered in a millisecond. A line stays the entry it was, and goes to the
  # backend it was meant for.
  #
  # Lines of one thread stay in order; those of different threads can be a millisecond out of order. None is dropped: a
  # request waits while its lane is full.
  class AccessLog
    alias Line = {::Log::Entry, ::Log::Backend}

    # As many lines as `Log`'s own queue holds.
    LANE_SIZE = 2048

    # How long the first line waits for others.
    HOLD = 1.millisecond

    # The one all servers of the process share, as they share their threads.
    class_getter default : AccessLog { new.tap(&.close_at_exit) }

    # The lines of one thread.
    class Lane
      def initialize(@log : AccessLog, @size : Int32)
        @mutex = Mutex.new
        @room = Sync::ConditionVariable.new(@mutex)
        @lines = [] of Line
        @spare = [] of Line
        @closed = false
      end

      # Waits while the lane is full. Once the log is closed, the line goes to the backend from here.
      def push(entry : ::Log::Entry, backend : ::Log::Backend) : Nil
        taken = @mutex.synchronize do
          while @lines.size >= @size && !@closed
            @room.wait
          end
          @lines << {entry, backend} unless @closed
        end
        taken ? @log.wake : @log.dispatch(entry, backend)
      end

      def empty? : Bool
        @mutex.synchronize { @lines.empty? }
      end

      # What gathered so far. The caller clears it before it takes the next.
      protected def take : Array(Line)
        @mutex.synchronize do
          @lines, @spare = @spare, @lines
          @room.broadcast if @spare.size >= @size
          @spare
        end
      end

      protected def close : Nil
        @mutex.synchronize do
          @closed = true
          @room.broadcast
        end
      end
    end

    @lanes = [] of Lane
    @lock = Mutex.new
    # Held while lines are passed on, so that `flush` waits for those already taken.
    @passing = Mutex.new
    @wake = ::Channel(Nil).new(1)
    # Whether the fiber waits for `@wake`, or is about to.
    @idle = Atomic(Bool).new(true)
    @started = false

    # *error* is where lines go that the backend refuses.
    def initialize(@lane_size : Int32 = LANE_SIZE, @thread : FiberThread = FiberThread.default, @error : IO = STDERR)
    end

    # A new lane, for one thread.
    def lane : Lane
      @lock.synchronize do
        lane = Lane.new(self, @lane_size)
        @lanes += [lane] # a new array: the fiber may be reading the old one
        unless @started
          @started = true
          @thread.spawn(name: "azu-access-log") { run }
        end
        lane
      end
    end

    # What `App#start` and `Azu.shutdown` call. Makes nothing when no server had several threads.
    def self.flush : Nil
      @@default.try(&.flush)
    end

    # Passes on every line written before the call, those the fiber has already taken included.
    def flush : Nil
      pass_on
    end

    # The same, and lanes hold no more lines.
    def close : Nil
      @lock.synchronize { @lanes }.each(&.close)
      pass_on
    end

    # Before `Log` closes its queue: `at_exit` blocks run last first, and `Log` registers its own when it is required.
    protected def close_at_exit : Nil
      at_exit { close }
    end

    # The lane was locked after its line was added, and `run` looks at the lanes after it has set `@idle`: either that
    # look finds the line, or `@idle` is seen here.
    protected def wake : Nil
      @wake.send(nil) if @idle.get && @idle.swap(false)
    end

    private def run : Nil
      loop do
        @wake.receive
        loop do
          sleep HOLD
          next if pass_on
          @idle.set(true)
          break if @lanes.all?(&.empty?) || !@idle.swap(false)
        end
      end
    end

    # Whether there was any line.
    private def pass_on : Bool
      @passing.synchronize do
        any = false
        @lanes.each do |lane|
          lines = lane.take
          next if lines.empty?
          any = true
          lines.each { |(entry, backend)| dispatch(entry, backend) }
          lines.clear
        end
        any
      end
    end

    # A backend that raises costs neither the other lines nor the fiber, nor the request. `Log`'s queue does once the
    # program is ending. The line is written plainly then, rather than lost; in one piece, as other threads do the same.
    protected def dispatch(entry : ::Log::Entry, backend : ::Log::Backend) : Nil
      backend.dispatch(entry)
    rescue ex
      begin
        @error << "#{entry.timestamp.to_rfc3339} #{entry.severity.label} #{entry.source}: #{entry.message} (not logged: #{ex.message})\n"
      rescue
        # nobody reads standard error either: requests are still served
      end
    end
  end
end
