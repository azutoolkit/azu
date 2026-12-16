require "../instrumentation"

module Azu
  module Dev
    # The most recent mail deliveries of this process, for the dashboard's Mail tab. It keeps what
    # `Instrumentation::MailEvent` carries: who built the message, the transport, how many recipients and how it
    # went. No address, subject or body. Bounded: the oldest delivery leaves when a new one arrives at capacity.
    class MailStore
      MAX_DELIVERIES = 200

      record Delivery, at : Time, event : Instrumentation::MailEvent do
        delegate origin, transport, recipients, error, duration, to: event

        def delivered? : Bool
          event.delivered
        end
      end

      class_getter instance : MailStore = MailStore.new

      getter capacity : Int32

      def initialize(@capacity : Int32 = MAX_DELIVERIES)
        raise ArgumentError.new("capacity must be positive, got #{@capacity}") unless @capacity > 0
        @deliveries = Deque(Delivery).new
        @mutex = Mutex.new
      end

      def record(event : Instrumentation::MailEvent, at : Time = Clock.now) : Nil
        @mutex.synchronize do
          @deliveries.shift if @deliveries.size >= @capacity
          @deliveries << Delivery.new(at, event)
        end
      end

      # Oldest first.
      def deliveries : Array(Delivery)
        @mutex.synchronize { @deliveries.to_a }
      end

      def failed : Int32
        @mutex.synchronize { @deliveries.count { |delivery| !delivery.delivered? } }
      end

      def clear : Nil
        @mutex.synchronize { @deliveries.clear }
      end
    end
  end
end
