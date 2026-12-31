require "./dashboard_snapshot"
require "./integration_events"
require "./mail_store"
require "./mail_preview_page"
require "./llm_store"

module Azu::Dev
  class DashboardSnapshot
    # Bounded, presentation-neutral data. No SQL parameters, cache keys or session
    # credentials leave the application. Both frontends use this provider's rules.
    def telemetry(config : Configuration)
      cache = cache_stats
      components = component_stats
      database = database_stats
      rt = runtime
      lat = latency
      extensions = IntegrationEvents.snapshot
      mail = MailStore.instance.deliveries
      previews = mail_previews
      flags = Instrumentation.feature_flags.try(&.call)
      runs = Instrumentation.runs.try(&.call)
      llm = LLMStore.instance.calls
      storage = storage_section(config)
      mailbox = mailbox_section(config)
      {
        sessions: extensions[:sessions],
        mailers:  mail_section(mail, extensions[:mailers], previews),
        storage:  storage,
        mailbox:  mailbox,
        flags:    flag_section(flags),
        runs:     run_section(runs),
        llm:      llm_section(llm),
        process:  {name: ENV["AZU_APP_NAME"]?.try(&.[0, 256]), pid: rt.pid, port: config.port, started_at: start_time.to_rfc3339,
                  uptime_seconds: uptime.total_seconds, crystal: rt.crystal, environment: rt.environment,
                  rss_bytes: rss_bytes, heap_bytes: rt.heap},
        features: {sessions: extensions[:sessions][:backend] ? "enabled" : "unavailable",
                   mailers: availability(!extensions[:mailers][:registered].empty? || !mail.empty? || !previews.empty?),
                   storage: availability(!storage.nil?),
                   mailbox: availability(!mailbox.nil?),
                   flags: availability(!flags.nil?),
                   runs: availability(!runs.nil?),
                   llm: availability(!llm.empty?),
                   requests: config.performance_enabled? ? "enabled" : "disabled",
                   cache: config.cache_config.enabled? ? "enabled" : "disabled",
                   database: database.active ? "enabled" : "unavailable",
                   components: config.performance_enabled? ? "enabled" : "unavailable",
                   profiler: config.performance_profiling_enabled? ? "enabled" : "disabled"},
        health:   {score: health_score, measured: measured?, insights: insights.map { |i| {status: i.status.to_s, message: i.message, detail: i.detail, section: i.tab} }},
        requests: {total: stats.total_requests, failed: stats.error_requests, error_rate: stats.error_rate,
                   rps: requests_per_second, p50_ms: lat.try(&.p50), p95_ms: lat.try(&.p95), p99_ms: lat.try(&.p99),
                   recent_errors: recent_errors.first(10).map { |request| {method: request.method, path: Env.redact_url(request.path)[0, 512], status: request.status_code} }},
        routes: {total: routes.size, methods: routes.map { |route| route["method"] }.tally,
                 recent: routes.first(100).map { |route| {method: route["method"], path: route["path"][0, 512], handler: route["handler"][0, 256]} }},
        pipeline: {handlers: pipeline_steps.first(EXPORTED_ROWS).map { |step| {name: step.name[0, 256], note: step.note} }},
        series:   {memory: memory_series(120), latency: latency_series(120), traffic: traffic_series(24)},
        tracing:  {histogram: latency_histogram.map { |b| {label: b.label, count: b.count} },
                  slowest: slowest_requests.map { |request| {method: request.method, path: Env.redact_url(request.path)[0, 512], ms: request.processing_time} },
                  endpoints: endpoint_stats.map { |e| {name: e.name[0, 256], count: e.count, avg_ms: e.avg, p95_ms: e.p95, max_ms: e.max, error_rate: e.error_rate} }},
        profiler: {spans: profiler_spans.map { |name, values| {name: name[0, 256], values: values} }, leak_suspected: memory_leak_suspected?},
        cache:    {total: cache.total, gets: cache.gets, sets: cache.sets, deletes: cache.deletes,
                hit_rate: cache.gets > 0 ? cache.hit_rate : nil, error_rate: cache.error_rate, avg_ms: cache.avg_ms,
                written_bytes: cache.written_bytes, breakdown: cache_breakdown,
                recent: recent_cache_operations.map { |op| {at: op.timestamp.to_rfc3339, operation: op.operation, store: op.store_type, ms: op.processing_time, hit: op.hit, failed: !op.successful?} }},
        components: {active: components.active, mounts: components.mounts, unmounts: components.unmounts,
                     refreshes: components.refreshes, avg_age: components.avg_age,
                     recent: recent_component_events.map { |e| {at: e.timestamp.to_rfc3339, type: e.component_type[0, 256], event: e.event, ms: e.processing_time, memory_delta: e.memory_delta} }},
        database: {active: database.active, queries: database.queries, slow: database.slow, n_plus_one: database.n_plus_one,
                   avg_ms: database.avg_ms, errors: database.errors, pool_waits: database.pool_waits,
                   transactions: database_transactions.map { |transaction| {id: transaction.id, nested: transaction.nested, state: transaction.state, ms: transaction.duration_ms} }},
      }
    end

    EXPORTED_ROWS = 100

    # Model calls (`Azu::LLM.call`, kept by `LLMStore`): counts, tokens paid for (a replayed call costs none) and the
    # newest calls. Digests, never prompts.
    private def llm_section(calls : Array(LLMStore::Entry))
      paid = calls.select(&.event.outcome.in?("ok", "stopped"))
      {calls: calls.size, replayed: calls.count { |entry| entry.event.outcome == "replayed" },
       errors: calls.count { |entry| entry.event.outcome == "error" },
       tokens_in: paid.sum { |entry| entry.event.tokens_in || 0_i64 },
       tokens_out: paid.sum { |entry| entry.event.tokens_out || 0_i64 },
       recent: calls.last(EXPORTED_ROWS).reverse.map { |entry| llm_row(entry) }}
    end

    private def llm_row(entry : LLMStore::Entry)
      event = entry.event
      {at: entry.at.to_rfc3339, model: event.model[0, 256], prompt_sha256: event.prompt_sha256,
       tokens_in: event.tokens_in, tokens_out: event.tokens_out, ms: event.duration.total_milliseconds,
       outcome: event.outcome, error: event.error.try(&.[0, 256]), run: event.run_id.try(&.[0, 256]),
       step: event.step.try(&.[0, 256])}
    end

    private def mail_previews : Array(Instrumentation::MailPreview)
      Instrumentation.mail_previews.try(&.call) || [] of Instrumentation::MailPreview
    end

    # `azu/mail` deliveries (`MailStore`) and the ones an app reported by hand (`IntegrationEvents.delivery`),
    # newest first. Metadata only: who built the message, the transport, how many recipients and how it went.
    # A preview is its name and where the dashboard shows it, never what it shows.
    private def mail_section(mail : Array(MailStore::Delivery), reported, previews : Array(Instrumentation::MailPreview))
      registered = reported[:registered].map { |row| {name: row[:name], preview: row[:preview], path: nil.as(String?)} }
      previews.first(EXPORTED_ROWS).each do |preview|
        path = ExceptionPage.dashboard_path.try { |dashboard| MailPreviewPage.path(dashboard, preview.name) }
        registered << {name: preview.name[0, 128], preview: path ? "Open #{path} in a browser" : "Mount the dev dashboard to see it", path: path}
      end
      {registered: registered, delivered: mail.count(&.delivered?),
       failed: mail.count { |delivery| !delivery.delivered? }, recent: mail_rows(mail, reported[:recent])}
    end

    # `azu/storage`: the services and the operations (`StorageStore`), newest first; nil while the app does not load it.
    # Names of services, bytes and outcomes: no key, no file name. What the tables hold is not here, since this runs
    # every second.
    private def storage_section(config : Configuration)
      return unless services = Instrumentation.storage_services.try(&.call(config))
      kept = StorageStore.instance.operations
      {services: services.map { |service| {name: service.name[0, 128], kind: service.kind[0, 128], main: service.main, durable: service.durable} },
       operations: kept.size, failed: kept.count(&.error), uploaded_bytes: storage_bytes(kept, "upload"), downloaded_bytes: storage_bytes(kept, "download"),
       variants: kept.count { |operation| operation.operation == "transform" && operation.error.nil? },
       tools: StorageStore.instance.tools.map { |tool| {purpose: tool.purpose, program: tool.program, package: tool.package} },
       recent: kept.last(EXPORTED_ROWS).reverse.map do |operation|
         {at: operation.at.to_utc.to_rfc3339, operation: operation.operation, service: operation.service[0, 128], bytes: operation.bytes,
          ms: operation.duration.total_milliseconds.round(2), error: operation.error.try(&.[0, 512])}
       end}
    end

    # `azu/mailbox/cql`: the mailboxes, how many mails have each status and what happened in this process (`MailboxStore`),
    # newest first; nil while the app does not load it. No address, and no pattern of a route, which can be one.
    private def mailbox_section(config : Configuration)
      return unless setup = Instrumentation.inbound_mail_setup.try(&.call(config))
      store = MailboxStore.instance
      kept, events = store.kept, store.events
      {routes: setup.routes.size, mailboxes: setup.routes.map(&.mailbox[0, 256]).uniq!.first(EXPORTED_ROWS), queued: setup.queued,
       counts: kept.try(&.counts), late: kept.try(&.late), events: events.size, failed: events.count(&.failed?),
       recent: events.last(EXPORTED_ROWS).reverse.map do |event|
         {at: event.at.to_utc.to_rfc3339, provider: event.provider[0, 128], status: event.status, mailbox: event.mailbox.try(&.[0, 256]),
          ms: event.duration.total_milliseconds.round(2), error: event.error.try(&.[0, 512])}
       end}
    end

    private def storage_bytes(kept : Array(StorageStore::Operation), name : String) : Int64
      kept.sum(0_i64) { |operation| operation.operation == name ? operation.bytes || 0_i64 : 0_i64 }
    end

    private def flag_section(flags : Array(Instrumentation::FeatureFlag)?)
      flags.try { |list| {total: list.size, on: list.count(&.active), list: flag_rows(list)} }
    end

    # `azu/runs`: the newest runs, how many wait for a person and how many failed. Names, states and errors only.
    private def run_section(runs : Array(Instrumentation::RunRow)?)
      runs.try do |list|
        {total: list.size, waiting: list.count(&.waiting), failed: list.count { |run| run.status == "failed" },
         list: list.first(EXPORTED_ROWS).map { |run| run_row(run) }}
      end
    end

    private def run_row(run : Instrumentation::RunRow)
      {id: run.id[0, 256], name: run.name[0, 256], status: run.status, actor: run.actor.try(&.[0, 256]),
       agent: run.agent, waiting: run.waiting, error: run.error.try(&.[0, 512]), started_at: run.started_at}
    end

    private def availability(present : Bool) : String
      present ? "enabled" : "unavailable"
    end

    private def mail_rows(mail : Array(MailStore::Delivery), reported)
      rows = mail.last(EXPORTED_ROWS).map do |delivery|
        {at: delivery.at.to_utc.to_rfc3339, name: delivery.origin[0, 128], outcome: delivery.delivered? ? "delivered" : "failed",
         transport: delivery.transport[0, 64].as(String?), recipients: delivery.recipients.to_i64.as(Int64?),
         ms: delivery.duration.total_milliseconds.round(2).as(Float64?), error: delivery.error.try(&.[0, 512])}
      end
      reported.each do |event|
        rows << {at: event[:at], name: event[:name], outcome: event[:outcome], transport: nil.as(String?),
                 recipients: nil.as(Int64?), ms: nil.as(Float64?), error: nil.as(String?)}
      end
      rows.sort_by! { |row| row[:at] }.reverse!.first(EXPORTED_ROWS)
    end

    # What `azu/features` knows about each flag. No scope ids: only how many scopes have a switch of their own.
    private def flag_rows(flags : Array(Instrumentation::FeatureFlag))
      flags.first(EXPORTED_ROWS * 2).map do |flag|
        {name: flag.name, active: flag.active, source: flag.source, default: flag.default, percentage: flag.percentage,
         scoped: flag.scoped, description: flag.description.try(&.[0, 512])}
      end
    end
  end
end
