require "http/web_socket"

module Azu
  abstract class Channel
    # What one connection still has to write: a bounded queue drained by one fiber.
    #
    # `Channel#send` used to write to the socket on the caller's fiber, which for a broadcast is the
    # broadcaster's (or the one fiber that listens to Redis): a single peer that stopped reading stalled every
    # other subscriber. Frames are queued here instead, and written in order by a fiber of the connection's own,
    # started with the first frame. A peer that lets the queue fill is the caller's to close (`push` is false).
    #
    # That fiber runs on the thread the outbox was made on, which reads the socket, not on that of a broadcaster.
    class Outbox
      # A ping frame of the heartbeat.
      record Ping

      alias Frame = String | Bytes | Ping

      private record Close, code : HTTP::WebSocket::CloseCode, message : String?

      # How long `push` waits for the writer to take a frame before it reports a full queue.
      FULL_GRACE       = 5.milliseconds
      FULL_GRACE_STEPS = 5
      # How long, in all, pushes wait for the writer between two moments at which the queue was empty. A peer that
      # reads, but slower than it is sent to, would otherwise hold every push for `FULL_GRACE`: the broadcaster
      # (with Redis, the one fiber that listens for every topic) would run at that peer's pace for good.
      FULL_BUDGET = 100.milliseconds

      # *on_stop* runs once on the writer's fiber when it ends: with the error when a write failed, with nil
      # when the queue was closed.
      def initialize(@socket : HTTP::WebSocket, capacity : Int32, &@on_stop : Exception? ->)
        @waited = Atomic(Int64).new(0)
        @queue = ::Channel(Frame).new(capacity)
        @thread = FiberThread.current
        @mutex = Mutex.new
        @started = false
        @stopped = false
        @close = nil.as(Close?)
        @discard = Atomic(Bool).new(false)
      end

      # Queues *frame*. False only when the queue is full, which means the peer is not reading. A frame for an
      # outbox that is closing is dropped (true): the connection is ending.
      def push(frame : Frame) : Bool
        return true unless start
        offer(frame) || offer_after_wait(frame)
      rescue ::Channel::ClosedError
        true
      end

      # A burst from a fiber that never yields fills the queue of a healthy peer, so the writer gets a moment
      # before the queue counts as full: a yield, which is enough on one thread, then `FULL_GRACE` for a
      # writer on another thread. A peer that is not reading costs its sender this wait once, and one that reads
      # too slowly `FULL_BUDGET` in all: the caller closes it.
      private def offer_after_wait(frame : Frame) : Bool
        Fiber.yield
        return true if offer(frame)
        step = FULL_GRACE / FULL_GRACE_STEPS
        FULL_GRACE_STEPS.times do
          return false if @waited.get >= FULL_BUDGET.total_nanoseconds
          sleep step
          @waited.add(step.total_nanoseconds.to_i64)
          return true if offer(frame)
        end
        false
      end

      # Ends the outbox with a close frame, written after what is queued (or instead of it with *discard*).
      # Never touches the socket itself, so it returns at once whatever the peer does. False when the outbox
      # was already closing.
      def close(code : HTTP::WebSocket::CloseCode, message : String? = nil, *, discard : Bool = false) : Bool
        @mutex.synchronize do
          return false if @close || @stopped || @queue.closed?
          @close = Close.new(code, message)
          @discard.set(true) if discard
          spawn_writer unless @started
          @queue.close
        end
        true
      end

      # Ends the outbox without a close frame: the connection is over. What is queued is dropped.
      def finish : Nil
        @mutex.synchronize do
          @discard.set(true)
          @queue.close
        end
      end

      # True once the writer has ended, or when the outbox ended without ever starting one.
      def stopped? : Bool
        @mutex.synchronize { @stopped || (@queue.closed? && !@started) }
      end

      # True while a writer fiber exists for this outbox.
      def writing? : Bool
        @mutex.synchronize { @started && !@stopped }
      end

      # Starts the writer with the first frame. False when the outbox is closing.
      private def start : Bool
        @mutex.synchronize do
          return false if @queue.closed?
          spawn_writer unless @started
        end
        true
      end

      # The caller holds @mutex.
      private def spawn_writer : Nil
        @started = true
        Azu.spawn_scoped("azu-ws-outbox", @thread) { drain }
      end

      private def offer(frame : Frame) : Bool
        select
        when @queue.send(frame)
          true
        else
          false
        end
      end

      # Any exception ends the writer as a failed write does: under TLS a write can fail with an
      # `OpenSSL::SSL::Error`, which is no `IO::Error`, and a writer that died without saying so would leave the
      # connection open with nobody writing to it.
      private def drain : Nil
        error = nil.as(Exception?)
        begin
          while frame = next_frame
            write(frame) unless @discard.get
          end
          @close.try { |close| @socket.close(close.code, close.message) }
        rescue ex
          error = ex
        end
        @mutex.synchronize do
          @stopped = true
          @queue.close
        end
        @on_stop.call(error)
      end

      # The next frame, nil once the queue is closed and empty. An empty queue is the peer having caught up: the
      # pushes may wait for it again.
      private def next_frame : Frame?
        select
        when frame = @queue.receive?
          frame
        else
          @waited.set(0)
          @queue.receive?
        end
      end

      private def write(frame : Frame) : Nil
        case frame
        in String then @socket.send(frame)
        in Bytes  then @socket.send(frame)
        in Ping   then @socket.ping
        end
      end
    end
  end
end
