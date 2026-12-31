# Development and diagnostics: the dev dashboard (`Handler::DevDashboard`), request, cache and component
# metrics (`Handler::PerformanceMonitor`, `PerformanceMetrics`, `PerformanceReporter`), the server errors behind its
# Errors tab (`ErrorStore`), and the profiler and memory leak detector (`DevelopmentTools`).
#
# Opt in with `require "azu/dev"` after `require "azu"`. Core only exposes `Azu::Instrumentation`; this
# file plugs the metrics and the profiler into it.
require "../../azu"
require "./configuration"
require "./performance_reporter"
require "./error_store"
require "./mail_store"
require "./storage_store"
require "./llm_store"
require "./observation"
require "./traces"
require "./tasks"
require "./settings"
require "./flags"
require "./sign_in"
require "./example"
require "./sql_box"
require "./exception_signals"
require "./dev_dashboard_component"
require "./dev_dashboard"
require "./telemetry"

module Azu
  module Dev
    # Whether the configuration the code runs under has request monitoring on.
    def self.monitoring? : Bool
      Azu.current_config.performance_enabled? || Observation.watching?
    end

    # Metrics of the configuration the code runs under, when it has request monitoring on.
    def self.metrics : PerformanceMetrics?
      config = Azu.current_config
      config.performance_monitor.try(&.metrics) if monitoring?
    end
  end

  Instrumentation.on_cache(-> { Dev.monitoring? }) do |op|
    Dev.metrics.try do |metrics|
      key, error = Dev.redacting? ? {Redaction.cache_key(op.key), Redaction.text(op.error)} : {op.key, op.error}
      metrics.record_cache(key, op.operation, op.store, op.duration_ms, op.hit, op.key_size, op.value_size, op.ttl, error)
    end
  end

  Instrumentation.on_component(-> { Dev.monitoring? }) do |event|
    Dev.metrics.try do |metrics|
      metrics.record_component(event.id, event.type, event.event, event.duration_ms, event.memory_before, event.memory_after, event.age)
    end
  end

  # Server errors are kept for the dashboard's Errors tab: in development, and without values where `Observation` is on.
  Instrumentation.on_exception(-> { Dev.keeping_errors? }) do |report|
    ErrorStore.instance.record(Dev.redacting? ? Dev.redacted(report) : report)
  end

  ExceptionPage.on_panels { |report| Dev::ExceptionSignals.panels(report) }

  # `azu/mail` deliveries, for the dashboard's Mail tab and the telemetry `azu dev` reads: who built the message and
  # the outcome, never the message.
  Instrumentation.on_mail(-> { Dev.observing? }) do |event|
    Dev::MailStore.instance.record(Dev.redacting? ? event.copy_with(error: Redaction.text(event.error)) : event)
  end

  # Inbound mail of `azu/mailbox`, for the Mailbox tab and the telemetry: the provider, the mailbox and the outcome.
  Instrumentation.on_inbound_mail(-> { Dev.observing? }) do |event|
    Dev::MailboxStore.instance.record(Dev.redacting? ? event.copy_with(error: Redaction.text(event.error)) : event)
  end

  # File operations of `azu/storage`, for the Storage tab and the telemetry: the service, the bytes and the outcome.
  Instrumentation.on_storage(-> { Dev.observing? }) do |event|
    Dev::StorageStore.instance.record(event)
  end

  # Model calls (`Azu::LLM.call`), for the telemetry `azu dev` reads: the model, the prompt's digest, tokens and the
  # outcome, never the prompt or the answer.
  Instrumentation.on_llm(-> { Dev.observing? }) do |event|
    Dev::LLMStore.instance.record(event)
  end

  Instrumentation.on_prepare do |config|
    config.development_tools.profiler.enabled = true if config.performance_profiling_enabled?
    if config.performance_memory_monitoring?
      config.development_tools.memory_detector.start_monitoring
      config.memory_monitor_started = true
    end
  end

  Instrumentation.on_finalize do |config|
    config.development_tools.memory_detector.stop_monitoring if config.memory_monitor_started?
  end
end
