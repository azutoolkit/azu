module Azu
  module AI
    # One streamed answer while it is written. `stop` ends it from any fiber, also while the model
    # has not said a word yet: `AI.stream` then raises `Stopped`.
    class Handle
      # The tokens the provider has told so far; those of the answer usually come at its end.
      property tokens_in : Int64 = 0_i64
      property tokens_out : Int64 = 0_i64
      @socket : TCPSocket? = nil
      @stopped = false
      # `stop` may come from another thread than the one that reads.
      @mutex = Mutex.new

      def stop : Nil
        socket = @mutex.synchronize do
          @stopped = true
          @socket
        end
        Handle.shut(socket) if socket
      end

      def stopped? : Bool
        @mutex.synchronize { @stopped }
      end

      # :nodoc: Raises `Stopped` once `stop` was called.
      def check : Nil
        raise Stopped.new("The answer was stopped") if stopped?
      end

      # :nodoc: Waits between two attempts, and no longer than until `stop`.
      def pause(span : Time::Span) : Nil
        while span.positive?
          Clock.sleep(Math.min(span, 100.milliseconds))
          check
          span -= 100.milliseconds
        end
      end

      # :nodoc: The connection `stop` shuts, while the block runs.
      def holding(socket : TCPSocket, & : -> T) : T forall T
        @mutex.synchronize { @socket = socket }
        check
        yield
      ensure
        @mutex.synchronize { @socket = nil }
      end

      # :nodoc: Ends reads and writes that wait, in whichever fiber; the owner still closes the socket.
      def self.shut(socket : TCPSocket) : Nil
        socket.close_write
        socket.close_read
      rescue IO::Error
        # It is closed already.
      end
    end
  end
end
