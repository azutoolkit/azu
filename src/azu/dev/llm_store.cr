require "../instrumentation"

module Azu
  module Dev
    # The most recent model calls of this process (`Azu::LLM.call`), for the telemetry `azu dev` reads. It keeps what
    # `Instrumentation::LLMEvent` carries: the model, the prompt's digest, tokens, time and outcome. No prompt and no
    # answer. Bounded: the oldest call leaves when a new one arrives at capacity.
    class LLMStore
      MAX_CALLS = 200

      record Entry, at : Time, event : Instrumentation::LLMEvent

      class_getter instance : LLMStore = LLMStore.new

      getter capacity : Int32

      def initialize(@capacity : Int32 = MAX_CALLS)
        raise ArgumentError.new("capacity must be positive, got #{@capacity}") unless @capacity > 0
        @calls = Deque(Entry).new
        @mutex = Mutex.new
      end

      def record(event : Instrumentation::LLMEvent, at : Time = Clock.now) : Nil
        @mutex.synchronize do
          @calls.shift if @calls.size >= @capacity
          @calls << Entry.new(at, event)
        end
      end

      # Oldest first.
      def calls : Array(Entry)
        @mutex.synchronize { @calls.to_a }
      end

      def clear : Nil
        @mutex.synchronize { @calls.clear }
      end
    end
  end
end
