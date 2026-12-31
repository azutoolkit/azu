require "http/client"
require "../../azu"
require "../flight_recorder/flight_recorder"
require "./trace"
require "./observation"

class Fiber
  # :nodoc: The trace of what this fiber serves.
  property azu_trace : Azu::Dev::Trace?
end

module Azu
  module Dev
    # Fills the traces of the development dashboard. `Handler::PerformanceMonitor` opens one for each request, and a job
    # that runs in this process opens its own. What `Instrumentation` reports is reported in the fiber that did the work,
    # so it goes to the trace of that fiber. A fiber the application started has none, and finds its request by the id of
    # `RequestContext.with`; without that its work is in no trace.
    module Traces
      def self.enabled? : Bool
        Dev.observing? && Azu.current_config.traces.enabled?
      end

      # :nodoc:
      def self.open(context : HTTP::Server::Context) : Trace?
        return unless enabled?
        request = context.request
        payload = keep_payload(context) if Azu.current_config.traces.payloads? && !Dev.redacting?
        target = Dev.redacting? ? Redaction.path(request.resource) : Env.redact_url(request.resource)
        trace = TraceStore.instance.open do |id|
          Trace.new(id, :request, request.method, target, request_id: request.headers["X-Request-ID"]?, payload: payload)
        end
        Fiber.current.azu_trace = trace
      end

      # :nodoc: No handler answered *error*: the server will, with a 500.
      def self.fail(trace : Trace, error : Exception) : Nil
        trace.error = error.class.name
        trace.status = 500
      end

      # :nodoc:
      def self.close(trace : Trace, context : HTTP::Server::Context, endpoint : String, duration : Float64) : Nil
        Fiber.current.azu_trace = nil
        route = context.matched_route
        trace.endpoint = route.try(&.target.handler_name) || endpoint
        trace.status ||= context.response.status_code
        trace.request_id = context.request.headers["X-Request-ID"]? || trace.request_id
        trace.payload.try do |payload|
          payload.response, payload.response_omitted = payload.copied.try(&.kept(context.response.headers)) || {nil, nil}
          payload.copied = nil
        end
        TraceStore.instance.close(trace, duration)
        Seen.instance.record({"endpoints", route.target.handler_name}, trace.touched) if route
      end

      # A job's state changed (`Instrumentation.on_job`). A job that runs within a request, as in a spec, is part of it.
      protected def self.job(job : JobMetric) : Nil
        fiber = Fiber.current
        current = fiber.azu_trace
        if job.state == "enqueued" && (name = job.job_class)
          touch({"jobs", name})
        end
        return if current.try(&.kind.request?)

        if job.state == "running" && job.job_class
          TraceStore.instance.drop(current) if current # its worker gave up on it
          open_job(job, fiber)
        elsif current && current.job_id == job.id && (duration = job.duration_ms)
          fiber.azu_trace = nil
          current.error = error_of(job)
          TraceStore.instance.close(current, duration)
          Seen.instance.record(worker(current), current.touched)
        end
      end

      private def self.error_of(job : JobMetric) : String?
        Dev.redacting? ? Redaction.text(job.error) : job.error
      end

      private def self.open_job(job : JobMetric, fiber : Fiber) : Nil
        enqueued_by(job)
        fiber.azu_trace = TraceStore.instance.open do |id|
          Trace.new(id, :job, "JOB", job.queue, job.job_class, job.request_id, job.id)
        end
      end

      # A job held until the response was sent is enqueued when its request's trace has ended.
      private def self.enqueued_by(job : JobMetric) : Nil
        return unless (name = job.job_class) && job.queue != "runs"
        return unless request = job.request_id.try { |id| TraceStore.instance.for_request(id) }
        node = {"jobs", name}
        if request.open?
          TraceStore.instance.touch(request, node)
        elsif endpoint = request.endpoint
          Seen.instance.record({"endpoints", endpoint}, {node})
        end
      end

      # A step of a durable run is recorded as a job named `<run>/<step>`: on the map it is the run.
      private def self.worker(trace : Trace) : Seen::Node
        name = trace.endpoint || trace.path
        trace.path == "runs" && name.includes?('/') ? {"runs", name.rpartition('/')[0]} : {"jobs", name}
      end

      # The trace the current fiber works for.
      def self.current : Trace?
        if trace = Fiber.current.azu_trace
          # The id the application sees, which a RequestId handler may have chosen after the trace was opened.
          trace.request_id = RequestContext.current?.try(&.request_id) || trace.request_id if trace.kind.request?
          return trace
        end
        RequestContext.current?.try { |info| TraceStore.instance.for_request(info.request_id) }
      end

      # Notes that what the current fiber works for used *node*.
      def self.touch(node : Seen::Node) : Nil
        current.try { |trace| TraceStore.instance.touch(trace, node) }
      end

      # Adds an operation that ended just now.
      def self.add(source : Trace::Source, name : String, duration : Float64, detail : String? = nil, error : String? = nil, pattern : String? = nil,
                   statement : String? = nil, caller : String? = nil) : Nil
        return unless trace = current
        error = Redaction.text(error) if Dev.redacting?
        start = {(Time.instant - trace.started).total_milliseconds - duration, 0.0}.max
        TraceStore.instance.push(trace, Trace::Span.new(source, name[0, 200], start, duration, detail.try(&.[0, 4000]),
          error.try(&.[0, 500]), pattern, statement.try(&.[0, 4000]), caller))
      end

      protected def self.query(query : QueryMetric) : Nil
        detail = query.params_shown? && !query.params.empty? ? "#{query.sql}\n#{query.params.join(", ")}" : query.sql
        detail = "#{detail}\n#{query.caller}" if query.caller
        add :sql, {query.operation, query.table}.join(' ').strip, query.duration_ms, detail, query.error,
          (query.normalized_sql if query.select?), query.normalized_sql, query.caller
        QueryAnalysis.tables(query.sql).each { |table| touch({"tables", table}) }
      end

      # A part of a path that looks like a key: a webhook's address holds one.
      KEY = /[^\/]*(?=[^\/]*\d)(?=[^\/]*[a-z])[^\/]{20,}/i

      # :nodoc: Times a request this application sends. The address is kept without its query and what looks like a key.
      def self.outgoing(request : HTTP::Request, host : String, &)
        return yield unless Traces.enabled? && Traces.current
        started = Time.instant
        begin
          response = yield
        rescue ex
          sent(request, host, started, error: ex.class.name)
          raise ex
        end
        sent(request, host, started, response.is_a?(HTTP::Client::Response) ? "answered #{response.status_code}" : nil)
        response
      end

      private def self.sent(request : HTTP::Request, host : String, started : Time::Instant, answer : String? = nil, error : String? = nil) : Nil
        touch({"hosts", host})
        path = Dev.redacting? ? Redaction.path(request.path) : request.path.gsub(KEY, "[key]")
        add :http, "#{request.method} #{host}#{path}", (Time.instant - started).total_milliseconds, answer, error
      end

      private def self.keep_payload(context : HTTP::Server::Context) : Trace::Payload
        input = recorder.record(context)
        payload = Trace::Payload.new(input.headers, input.body, input.body_omitted)
        context.response.output = payload.copied = Copied.new(context.response.output, recorder)
        payload
      end

      # The scrubbing of `azu/flight_recorder`, with the names the application added there.
      private def self.recorder : FlightRecorder::Recorder
        FlightRecorder::Recorder.new.tap do |recorder|
          recorder.capacity = 1
          recorder.max_body = Azu.current_config.traces.max_body
          recorder.scrub = FlightRecorder.recorder.scrub
        end
      end

      # Passes a response on and keeps a copy of its beginning.
      class Copied < IO
        def initialize(@output : IO, @recorder : FlightRecorder::Recorder)
          @copy = IO::Memory.new
          @size = 0_i64
        end

        def read(slice : Bytes) : Int32
          raise IO::Error.new("a response cannot be read")
        end

        def write(slice : Bytes) : Nil
          @size += slice.size
          @copy.write(slice) if @size <= @recorder.max_body
          @output.write(slice)
        end

        def flush : Nil
          @output.flush
        end

        def close : Nil
          @output.close
        end

        def closed? : Bool
          @output.closed?
        end

        # The body without its credentials, or why there is none.
        def kept(headers : HTTP::Headers) : {String?, String?}
          return {nil, "none was seen"} if @size.zero?
          return {nil, "it is compressed"} if headers.has_key?("Content-Encoding")
          type = headers["Content-Type"]?.try(&.split(';').first.strip.downcase) || "unknown"
          return {nil, "content type #{type}"} unless FlightRecorder::Recorder::SCRUBBED_BODY_TYPES.includes?(type)
          return {nil, "#{@size} bytes"} if @size > @recorder.max_body
          @recorder.scrub_body(type, @copy.to_s)
        end
      end

      ENABLED = -> { Traces.enabled? }

      Instrumentation.on_query(ENABLED) { |query| Traces.query(query) }
      Instrumentation.on_job(ENABLED) { |job| Traces.job(job) }

      # A request that a handler answered with an error page.
      Instrumentation.on_exception(ENABLED) do |report|
        Fiber.current.azu_trace.try { |trace| trace.error = report.exception_class if trace.kind.request? }
      end

      Instrumentation.on_transaction(ENABLED) do |transaction|
        Traces.add :transaction, transaction.state.gsub('_', ' '), transaction.duration_ms || 0.0, error: transaction.error
      end

      Instrumentation.on_cache(ENABLED) do |op|
        found = op.hit.nil? ? op.store : "#{op.store}, #{op.hit ? "hit" : "miss"}"
        Traces.touch({"stores", "#{op.store} cache"})
        Traces.add :cache, "#{op.operation} #{Dev.redacting? ? Redaction.cache_key(op.key) : op.key}", op.duration_ms, found, op.error
      end

      Instrumentation.on_redis(ENABLED) do |command|
        Traces.touch({"stores", "Redis"})
        Traces.add :redis, command.operation, command.duration_ms, command.client, command.error
      end

      Instrumentation.on_component(ENABLED) { |event| Traces.add :component, "#{event.type} #{event.event}", event.duration_ms }

      Instrumentation.on_mail(ENABLED) do |event|
        Traces.touch({"mailers", event.origin})
        Traces.add :mail, event.origin, event.duration.total_milliseconds, "through #{event.transport}, to #{event.recipients}", event.error
      end

      Instrumentation.on_storage(ENABLED) do |event|
        Traces.touch({"stores", "#{event.service} files"})
        Traces.add :storage, "#{event.operation} (#{event.service})", event.duration.total_milliseconds, event.bytes.try(&.humanize_bytes) || "", event.error
      end

      Instrumentation.on_llm(ENABLED) do |event|
        Traces.touch({"models", event.model})
        Traces.add :model, event.model, event.duration.total_milliseconds,
          "#{event.outcome}, #{event.tokens_in || "?"} tokens in, #{event.tokens_out || "?"} out", event.error
      end
    end
  end
end

class HTTP::Client
  def_around_exec do |request|
    Azu::Dev::Traces.outgoing(request, host) { yield }
  end
end
