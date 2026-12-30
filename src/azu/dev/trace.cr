require "json"
require "../env"
require "./seen"

module Azu
  module Dev
    # `config.traces`: what the traces of the development dashboard keep.
    class TraceSettings
      property? enabled : Bool = true
      # Keep the headers and bodies of requests, and the bodies of responses, without the credentials in them. Off
      # unless `AZU_TRACE_PAYLOADS=true`.
      property? payloads : Bool = ENV["AZU_TRACE_PAYLOADS"]? == "true"
      # Bodies above this many bytes are not kept.
      property max_body : Int32 = 16_384
    end

    # What one request, or one run of a background job, did and when: a line for each statement, cache operation, mail
    # and so on, with its start and duration. `Traces` fills it.
    class Trace
      MAX_SPANS = 500

      enum Kind
        Request
        Job
      end

      enum Source
        Sql
        Transaction
        Cache
        Redis
        Component
        Mail
        Storage
        Model
        Http
      end

      # One operation. Times are milliseconds; `start` counts from the start of the trace.
      class Span
        include JSON::Serializable

        getter source : Source
        getter name : String
        getter start : Float64
        getter duration : Float64
        # The whole statement, or more about the operation.
        @[JSON::Field(emit_null: false)]
        getter detail : String?
        @[JSON::Field(emit_null: false)]
        getter error : String?
        # A statement without its values, and the line of the application that sent it.
        @[JSON::Field(emit_null: false)]
        getter statement : String?
        @[JSON::Field(emit_null: false)]
        getter caller : String?
        # How many operations this one ran within, for the indentation.
        property depth : Int32 = 0
        # The statement without its values, by which repeated ones are found.
        @[JSON::Field(ignore: true)]
        getter pattern : String?
        # Which of the repeated statements this is one of.
        property? repeated : Bool = false

        def initialize(@source, @name, @start, @duration, @detail = nil, @error = nil, @pattern = nil, @statement = nil, @caller = nil)
        end

        def finish : Float64
          @start + @duration
        end

        # Whether *other* ran while this one did. The clock is read twice for each, so the ends may differ a little.
        def around?(other : Span) : Bool
          @start <= other.start + TOLERANCE && other.finish <= finish + TOLERANCE
        end

        TOLERANCE = 0.02
      end

      # What was sent and answered, when `TraceSettings#payloads?` is on. Credentials are replaced.
      class Payload
        include JSON::Serializable

        getter headers : Hash(String, String)
        @[JSON::Field(emit_null: false)]
        getter request : String?
        @[JSON::Field(emit_null: false)]
        property response : String?
        # Why a body that was sent is missing.
        @[JSON::Field(emit_null: false)]
        getter request_omitted : String?
        @[JSON::Field(emit_null: false)]
        property response_omitted : String?
        # :nodoc: The copy of what is being answered.
        @[JSON::Field(ignore: true)]
        property copied : Traces::Copied?

        def initialize(@headers, @request, @request_omitted)
        end
      end

      include JSON::Serializable

      getter id : String
      getter kind : Kind
      getter at : Time
      # The verb, or `JOB`.
      getter method : String
      # The request's target, or the queue.
      getter path : String
      property endpoint : String?
      property request_id : String?
      property status : Int32?
      property duration : Float64?
      # The class of the exception that failed the request, or the job's error.
      property error : String?
      getter payload : Payload?
      # Operations past `MAX_SPANS`, which are not kept.
      getter dropped : Int32 = 0

      @[JSON::Field(ignore: true)]
      getter job_id : String?
      @[JSON::Field(ignore: true)]
      getter started : Time::Instant = Time.instant

      # The tables, jobs, mailers, hosts and so on that it used, for the architecture map. Unlike the operations these
      # are all counted, up to `MAX_TOUCHED`.
      @[JSON::Field(ignore: true)]
      getter touched = Set(Seen::Node).new

      MAX_TOUCHED = 100

      @spans = [] of Span

      def initialize(@id, @kind, @method, @path, @endpoint = nil, @request_id = nil, @job_id = nil, @payload = nil, @at = Time.utc)
      end

      # :nodoc: `TraceStore` holds its lock around this.
      def push(span : Span) : Nil
        @spans.size < MAX_SPANS ? @spans << span : (@dropped += 1)
      end

      # :nodoc:
      def touch(node : Seen::Node) : Nil
        @touched << node if @touched.size < MAX_TOUCHED
      end

      # In the order they started, an operation before the ones that ran within it.
      def spans : Array(Span)
        @spans
      end

      def open? : Bool
        @duration.nil?
      end

      def name : String
        kind.job? ? (endpoint || path) : "#{method} #{path}"
      end

      def slow? : Bool
        (duration || 0.0) >= TraceStore::SLOW_MS
      end

      def failed? : Bool
        !error.nil? || (status || 0) >= 500
      end

      # Where the last operation ended: a fiber the request started can go on after the answer.
      def span_end : Float64
        ({duration || 0.0} + (@spans.empty? ? {0.0} : {@spans.max_of(&.finish)})).max
      end

      # Time spent in each kind of operation, without counting an operation that ran within another of the same kind.
      def totals : Array({Source, Int32, Float64})
        @spans.group_by(&.source).map do |source, group|
          outer = group.reject { |span| group.any? { |other| !other.same?(span) && other.around?(span) && !span.around?(other) } }
          {source, group.size, outer.sum(&.duration)}
        end.sort_by! { |total| -total[2] }
      end

      # One line about it, for the list of traces: what it did is counted, not named.
      def summary
        {
          id: id, kind: kind, at: at, method: method, path: path, endpoint: endpoint, request_id: request_id, status: status,
          duration: duration, error: error, operations: @spans.size + dropped, repeated: @spans.any?(&.repeated?),
          totals: totals.map { |source, count, milliseconds| {source: source, count: count, duration: milliseconds} },
        }
      end

      # A copy that no longer changes, sorted, with depths and repeated statements marked.
      def settled(threshold : Int32) : Trace
        copy = dup
        copy.arrange(threshold)
        copy
      end

      protected def arrange(threshold : Int32) : Nil
        counts = @spans.compact_map(&.pattern).tally
        @spans = @spans.map(&.dup).sort_by! { |span| {span.start, -span.duration} }
        parents = [] of Span
        @spans.each do |span|
          while (parent = parents.last?) && !parent.around?(span)
            parents.pop
          end
          span.depth = parents.size
          span.repeated = span.pattern.try { |pattern| threshold > 0 && counts[pattern] >= threshold } || false
          parents << span unless span.source.sql?
        end
      end
    end

    # The traces of this process, in memory. The newest are kept, and apart from them the newest that were slow or
    # failed, so a busy page does not push out the one worth looking at.
    class TraceStore
      MAX_TRACES  =   200
      MAX_NOTABLE =    50
      SLOW_MS     = 500.0

      class_getter instance : TraceStore = TraceStore.new

      def initialize(@capacity : Int32 = MAX_TRACES, @notable_capacity : Int32 = MAX_NOTABLE)
        @open = [] of Trace
        @recent = Deque(Trace).new
        @notable = Deque(Trace).new
        @next_id = 0_i64
        @mutex = Mutex.new
      end

      def open(& : String -> Trace) : Trace
        @mutex.synchronize do
          @next_id += 1
          trace = yield @next_id.to_s
          @open << trace
          trace
        end
      end

      def close(trace : Trace, duration : Float64) : Nil
        @mutex.synchronize do
          trace.duration = duration
          @open.reject!(&.same?(trace))
          keep(@recent, trace, @capacity)
          keep(@notable, trace, @notable_capacity) if trace.failed? || trace.slow?
        end
      end

      # Forgets a trace that will not end.
      def drop(trace : Trace) : Nil
        @mutex.synchronize { @open.reject!(&.same?(trace)) }
      end

      def push(trace : Trace, span : Trace::Span) : Nil
        @mutex.synchronize { trace.push(span) }
      end

      def touch(trace : Trace, node : Seen::Node) : Nil
        @mutex.synchronize { trace.touch(node) }
      end

      # The request with this id, the newest when a client used the id twice.
      def for_request(request_id : String) : Trace?
        @mutex.synchronize do
          {@open, @recent}.each do |traces|
            found = traces.reverse_each.find { |trace| trace.kind.request? && trace.request_id == request_id }
            return found if found
          end
        end
      end

      # The id of the newest kept trace of each request, by the id of the request.
      def by_request : Hash(String, String)
        @mutex.synchronize do
          {@notable, @recent}.each_with_object({} of String => String) do |traces, found|
            traces.each do |trace|
              trace.request_id.try { |request_id| found[request_id] = trace.id } if trace.kind.request?
            end
          end
        end
      end

      # Newest first.
      def traces : Array(Trace)
        threshold = Azu.current_config.database.n_plus_one_threshold
        @mutex.synchronize { (@recent.to_a | @notable.to_a).map(&.settled(threshold)) }.sort_by! { |trace| -trace.id.to_i64 }
      end

      def find(id : String) : Trace?
        threshold = Azu.current_config.database.n_plus_one_threshold
        @mutex.synchronize { (@recent.find { |trace| trace.id == id } || @notable.find { |trace| trace.id == id }).try(&.settled(threshold)) }
      end

      def clear : Nil
        @mutex.synchronize do
          @recent.clear
          @notable.clear
        end
      end

      private def keep(traces : Deque(Trace), trace : Trace, capacity : Int32) : Nil
        traces.shift if traces.size >= capacity
        traces << trace
      end
    end
  end
end
