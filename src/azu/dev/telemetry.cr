require "json"
require "socket"
require "./dashboard_export"
require "./traces"

module Azu
  module Dev
    # Reports to `azu dev`'s dashboard. `azu dev` creates a Unix socket (mode 0600) and passes its path as
    # AZU_TELEMETRY_SOCKET; in development the app connects and writes one JSON snapshot per line, once a second:
    # requests and the dashboard's numbers (with `PERFORMANCE_MONITORING=true`), SQL from the `QueryStore`, errors, jobs,
    # traces, the declared schema, and the GC heap. No route is exposed,
    # a snapshot that cannot be sent is dropped, and nothing runs without the variable.
    module Telemetry
      VERSION  = 1
      INTERVAL = 1.second
      RECENT   = 30

      @@started = false

      def self.start(config : Configuration, path : String? = ENV["AZU_TELEMETRY_SOCKET"]?) : Nil
        return if @@started || path.nil? || path.empty? || !config.env.development?

        @@started = true
        spawn(name: "azu-telemetry") { report(config, path) }
      end

      private def self.report(config : Configuration, path : String) : Nil
        socket : UNIXSocket? = nil
        loop do
          sleep INTERVAL
          begin
            unless socket
              socket = UNIXSocket.new(path)
              socket.write_timeout = 250.milliseconds
            end
            payload = snapshot(config).to_json
            next if payload.bytesize > 1_048_576
            socket.puts payload
            socket.flush
          rescue IO::Error | Socket::Error
            socket.try(&.close) rescue nil
            socket = nil # azu dev went away or is restarting: try again next time
          rescue ex
            config.log.warn { "Development telemetry sample unavailable (#{ex.class})" }
          end
        end
      end

      def self.snapshot(config : Configuration, metrics : PerformanceMetrics? = config.performance_monitor.try(&.metrics),
                        queries : QueryStore = QueryStore.instance, now : Time = Clock.now)
        Azu.with_config(config) do
          {
            v:         VERSION,
            at:        now.to_rfc3339,
            requests:  metrics.try { |monitored| requests(monitored, now) },
            sql:       sql(queries, config.database.slow_query_ms),
            errors:    errors(ErrorStore.instance),
            jobs:      jobs(JobStore.instance),
            traces:    traces(TraceStore.instance),
            database:  queries.adapter.try(&.schema_snapshot),
            dashboard: metrics.try { |monitored| DashboardSnapshot.new(monitored, monitored.start_time, config.log).telemetry(config) },
            runtime:   {heap_bytes: GC.stats.heap_size.to_i64, free_bytes: GC.stats.free_bytes.to_i64},
          }
        end
      end

      TRACES      = 20
      TRACE_SPANS = 60

      # The newest traces, and what they did without statements, details or bodies; nil when there are none.
      def self.traces(store : TraceStore)
        return unless Traces.enabled?
        recent = store.traces.first(TRACES)
        return if recent.empty?
        recent.map do |trace|
          {id: trace.id, kind: trace.kind.to_s.downcase, at: trace.at.to_local.to_s("%H:%M:%S"), method: trace.method,
           path: trace.path[0, 512], endpoint: trace.endpoint.try(&.[0, 256]), request_id: trace.request_id.try(&.[0, 128]),
           status: trace.status, ms: (trace.duration || 0.0).round(2), end_ms: trace.span_end.round(2), failed: trace.failed?,
           operations: trace.spans.size + trace.dropped,
           spans: trace.spans.first(TRACE_SPANS).map do |span|
             {source: span.source.to_s.downcase, name: exported_name(span), start: span.start.round(2), ms: span.duration.round(2),
              depth: span.depth, failed: !span.error.nil?, repeated: span.repeated?}
           end}
        end
      end

      # No cache key and no address leaves the application: the operation, and the host that was called.
      private def self.exported_name(span : Trace::Span) : String
        case span.source
        when .cache? then span.name.partition(' ').first
        when .http?  then span.name.partition('/').first
        else              span.name
        end[0, 100]
      end

      # The background jobs this process enqueued or ran (`JobStore`, filled by `azu/joobq`); nil when there are none.
      def self.jobs(store : JobStore)
        recent = store.jobs(RECENT)
        return if recent.empty?
        rows = recent.reverse.map do |job|
          {id: job.id, queue: job.queue, job: job.job_class, state: job.state, request_id: job.request_id,
           ms: job.duration_ms.try(&.round(2)), error: job.error}
        end
        {counts: store.counts, recent: rows}
      end

      def self.requests(metrics : PerformanceMetrics, now : Time)
        recent = metrics.recent_requests(500)
        last_ten = recent.count { |request| now - request.timestamp <= 10.seconds }
        times = recent.map(&.processing_time).sort!
        rows = recent.last(RECENT).reverse.map do |request|
          {at: request.timestamp.to_local.to_s("%H:%M:%S"), method: request.method, path: Azu::Env.redact_url(request.path),
           status: request.status_code, ms: request.processing_time.round(2), endpoint: request.endpoint}
        end
        {
          total:      metrics.aggregate_stats.total_requests,
          rps:        (last_ten / 10.0).round(2),
          p50_ms:     percentile(times, 0.5),
          p95_ms:     percentile(times, 0.95),
          errors_4xx: recent.count { |request| 400 <= request.status_code < 500 },
          errors_5xx: recent.count { |request| request.status_code >= 500 },
          recent:     rows,
        }
      end

      def self.sql(queries : QueryStore, slow_ms : Number)
        recent = queries.queries(limit: 500)
        pool = queries.pool.try do |snapshot|
          {open: snapshot.open, idle: snapshot.idle, in_flight: snapshot.in_flight, max: snapshot.max}
        end
        alerts = queries.n_plus_one.first(3).map do |alert|
          {sql: alert.normalized_sql, count: alert.count, endpoint: alert.endpoint, caller: alert.caller, suggestion: alert.suggestion}
        end
        slowest = recent.sort_by { |query| -query.duration_ms }.first(5).map { |query| {sql: query.normalized_sql, ms: query.duration_ms.round(2)} }
        rows = recent.last(100).reverse.map do |query|
          {id: query.id, at: Time.unix_ms(query.started_ms).to_s("%H:%M:%S"), sql: query.normalized_sql[0, 2000],
           ms: query.duration_ms.round(2), caller: query.caller, model: query.table, endpoint: query.endpoint,
           pool_wait_ms: query.pool_wait_ms.round(2)}
        end
        {
          total:      recent.size,
          avg_ms:     recent.empty? ? 0.0 : (recent.sum(&.duration_ms) / recent.size).round(2),
          slow:       slow_ms > 0 ? recent.count { |query| query.duration_ms >= slow_ms } : 0,
          pool:       pool,
          n_plus_one: alerts,
          slowest:    slowest,
          recent:     rows,
          histogram:  histogram(recent.map(&.duration_ms)),
        }
      end

      # No raw request/context or bound SQL parameters cross the local telemetry socket.
      # RequestInfo has already applied the exception page's redaction policy.
      def self.errors(store : ErrorStore)
        store.recent(10).map do |report|
          {id: report.id, at: report.timestamp.to_s("%H:%M:%S"), class: report.exception_class,
           message: report.message[0, 2000], route: report.request.route || report.request.line,
           params: report.request.params.first(30).map { |key, value| {key[0, 128], value[0, 512]} },
           frames: report.frames.first(40).map { |frame| frame.raw[0, 512] },
           problem: {type: "about:blank", title: report.status_text, status: report.status,
                     detail: report.message[0, 2000], instance: report.request.path, error_id: report.error_id}}
        end
      end

      def self.histogram(times : Array(Float64))
        bounds = [1.0, 5.0, 10.0, 50.0, 100.0]
        labels = ["<1", "1–5", "5–10", "10–50", "50–100", "≥100"]
        counts = Array.new(6, 0)
        times.each do |duration_ms|
          next unless duration_ms.finite? && duration_ms >= 0
          counts[bounds.index { |bound| duration_ms < bound } || 5] += 1
        end
        maximum = Math.max(1, counts.max)
        labels.map_with_index { |label, index| {label: label, count: counts[index], bar: counts[index] * 12 // maximum} }
      end

      private def self.percentile(sorted : Array(Float64), rank : Float64) : Float64
        return 0.0 if sorted.empty?
        sorted[((sorted.size - 1) * rank).round.to_i].round(2)
      end

      # For specs.
      def self.reset : Nil
        @@started = false
      end
    end
  end

  Instrumentation.on_prepare { |config| Dev::Telemetry.start(config) }
end
