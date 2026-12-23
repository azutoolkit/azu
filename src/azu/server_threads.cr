require "http/server"

module Azu
  # :nodoc:
  # The thread a fiber runs on, to start others on it: the fibers that use one socket have to stay together. Crystal
  # refuses to wait for a socket on two threads, and OpenSSL breaks when two threads use one connection.
  struct FiberThread
    {% if flag?(:execution_context) || !(flag?(:without_mt) || flag?(:preview_mt)) %}
      # Whether the program was built with threads that can be chosen: not with `-Dwithout_mt`, nor with the older
      # `-Dpreview_mt`.
      SELECTABLE = true

      def self.current : FiberThread
        new(Fiber::ExecutionContext.current)
      end

      # nil on a thread that Crystal's scheduler knows nothing of (`Thread.new`).
      def self.current? : FiberThread?
        Fiber::ExecutionContext.current?.try { |context| new(context) }
      end

      # The one the program starts on.
      def self.default : FiberThread
        new(Fiber::ExecutionContext.default)
      end

      # A new thread. It is never given back.
      def self.start(name : String) : FiberThread
        new(Fiber::ExecutionContext::Concurrent.new(name))
      end

      protected def initialize(@context : Fiber::ExecutionContext)
      end

      def spawn(name : String? = nil, &block : ->) : Fiber
        # `::spawn` where it does the same: the simulator (`azu/sim`) follows the fibers it starts
        return ::spawn(name: name, &block) if @context.same?(Fiber::ExecutionContext.current)
        @context.spawn(name: name, &block)
      end
    {% else %}
      SELECTABLE = false

      def self.current : FiberThread
        new
      end

      def self.current? : FiberThread?
        new
      end

      def self.default : FiberThread
        new
      end

      def self.start(name : String) : FiberThread
        new
      end

      def spawn(name : String? = nil, &block : ->) : Fiber
        ::spawn(name: name, &block)
      end
    {% end %}
  end

  # :nodoc:
  # The server of an app with `config.threads` above 1. Each connection is served on one thread, all its fibers
  # included, whatever the others do.
  #
  # The alternative, a default context with more threads, hardly uses the second as of Crystal 1.22: its threads mostly
  # take turns.
  class ThreadedServer < HTTP::Server
    # A thread and the connections it serves, with its own of what each request needs, so that threads do not wait for
    # each other.
    class Worker
      # Threads are never given back, so all servers of the process share them, also those started later.
      @@all = [] of Worker
      @@lock = Mutex.new

      def self.first(count : Int32) : Array(Worker)
        @@lock.synchronize do
          # a new array: `current?` reads the old one without the lock
          @@all += (@@all.size...count).map { |index| Worker.new("azu-http-#{index}") }
          @@all.first(count)
        end
      end

      # The one that runs the calling fiber; nil on any other thread. Asked for by what the fiber belongs to, not by the
      # thread of the system: Crystal may move all fibers of a worker to another one around a blocking call.
      def self.current? : Worker?
        return unless FiberThread::SELECTABLE
        all = @@all
        return if all.empty?
        thread = FiberThread.current?
        all.find { |worker| worker.thread == thread }
      end

      protected getter thread : FiberThread
      getter access_lines : AccessLog::Lane = AccessLog.default.lane
      getter id_entropy = RequestContext::IdEntropy.new
      @connections = Atomic(Int32).new(0)

      def initialize(name : String)
        @thread = FiberThread.start(name)
      end

      # Connections open now.
      def connections : Int32
        @connections.get(:relaxed)
      end

      def serve(&block : ->) : Nil
        # counted here, not in the fiber: the next connection may come before it runs
        @connections.add(1, :relaxed)
        @thread.spawn do
          block.call
        ensure
          @connections.sub(1, :relaxed)
        end
      end
    end

    def initialize(handler : HTTP::Handler, threads : Int32)
      super(handler)
      @workers = Worker.first(threads)
    end

    # To the thread with the fewest connections.
    protected def dispatch(io)
      @workers.min_by(&.connections).serve { serve_client(io) }
    end

    private def serve_client(io : IO) : Nil
      handle_client(io)
    end
  end
end
