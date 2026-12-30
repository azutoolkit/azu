require "../instrumentation"

module Azu
  module Dev
    # The most recent file operations of this process, for the dashboard's Storage tab. It keeps what
    # `Instrumentation::StorageEvent` carries: the operation, the service, how many bytes and how it went. No key, no
    # file name, no address. Bounded: the oldest operation leaves when a new one arrives at capacity.
    class StorageStore
      MAX_OPERATIONS = 200
      # How long what the tables hold is believed: the page asks on every live refresh.
      RECOUNT = 1.minute

      record Operation, at : Time, event : Instrumentation::StorageEvent do
        delegate operation, service, bytes, error, duration, to: event
      end

      class_getter instance : StorageStore = StorageStore.new

      getter capacity : Int32
      @kept : Instrumentation::StorageKept?
      @counted : Time::Instant?
      @tools = [] of Instrumentation::StorageTool
      @looked : Time::Instant?

      def initialize(@capacity : Int32 = MAX_OPERATIONS)
        raise ArgumentError.new("capacity must be positive, got #{@capacity}") unless @capacity > 0
        @operations = Deque(Operation).new
        @mutex = Mutex.new
      end

      def record(event : Instrumentation::StorageEvent, at : Time = Clock.now) : Nil
        @mutex.synchronize do
          @operations.shift if @operations.size >= @capacity
          @operations << Operation.new(at, event)
        end
      end

      # Oldest first.
      def operations : Array(Operation)
        @mutex.synchronize { @operations.to_a }
      end

      def failed : Int32
        @mutex.synchronize { @operations.count(&.error) }
      end

      # What the storage tables hold, counted at most once a minute; nil without `azu/storage/cql`, or when it cannot be
      # counted.
      def kept : Instrumentation::StorageKept?
        return unless count = Instrumentation.storage_kept
        return @kept if @counted.try { |time| Time.instant - time < RECOUNT }
        @counted = Time.instant
        @kept = begin
          count.call
        rescue ex
          Log.for("azu.dev").debug { "the storage tables could not be counted: #{ex.class.name}" }
          nil
        end
      end

      # The programs the storage modules need, looked for at most once a minute.
      def tools : Array(Instrumentation::StorageTool)
        return @tools unless look = Instrumentation.storage_tools
        return @tools if @looked.try { |time| Time.instant - time < RECOUNT }
        @looked = Time.instant
        @tools = look.call
      end

      def clear : Nil
        @counted = nil
        @looked = nil
        @mutex.synchronize { @operations.clear }
      end
    end
  end
end
