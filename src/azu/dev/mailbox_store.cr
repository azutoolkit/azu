require "../instrumentation"

module Azu
  module Dev
    # What happened to inbound mail in this process, for the dashboard's Mailbox tab, and what the mailbox tables hold. It
    # keeps what `Instrumentation::InboundMailEvent` carries: no address, no subject. Bounded, like `StorageStore`.
    class MailboxStore
      MAX_EVENTS = 200
      # How long what the tables hold is believed while nothing happens here: a worker is another process.
      RECOUNT = 1.minute

      record Entry, at : Time, event : Instrumentation::InboundMailEvent do
        delegate provider, mailbox, status, error, duration, to: event

        def failed? : Bool
          status == "failed"
        end
      end

      class_getter instance : MailboxStore = MailboxStore.new

      getter capacity : Int32
      @kept : Instrumentation::InboundMailKept?
      @counted : Time::Instant?

      def initialize(@capacity : Int32 = MAX_EVENTS)
        raise ArgumentError.new("capacity must be positive, got #{@capacity}") unless @capacity > 0
        @events = Deque(Entry).new
        @mutex = Mutex.new
      end

      def record(event : Instrumentation::InboundMailEvent, at : Time = Clock.now) : Nil
        @mutex.synchronize do
          @events.shift if @events.size >= @capacity
          @events << Entry.new(at, event)
          @counted = nil
        end
      end

      # Oldest first.
      def events : Array(Entry)
        @mutex.synchronize { @events.to_a }
      end

      def failed : Int32
        @mutex.synchronize { @events.count(&.failed?) }
      end

      # What the tables hold, asked again after an event or a minute; nil when they cannot be read.
      def kept : Instrumentation::InboundMailKept?
        return unless read = Instrumentation.inbound_mail_kept
        return @kept if @counted.try { |time| Time.instant - time < RECOUNT }
        @counted = Time.instant
        @kept = begin
          read.call
        rescue ex
          Log.for("azu.dev").debug { "the mailbox tables could not be read: #{ex.class.name}" }
          nil
        end
      end

      def clear : Nil
        @mutex.synchronize do
          @counted = nil
          @events.clear
        end
      end
    end
  end
end
