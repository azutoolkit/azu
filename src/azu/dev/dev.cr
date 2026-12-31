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
      Azu.current_config.performance_enabled?
    end

    # Metrics of the configuration the code runs under, when it has request monitoring on.
    def self.metrics : PerformanceMetrics?
      config = Azu.current_config
      config.performance_monitor.try(&.metrics) if config.performance_enabled?
    end
  end

  Instrumentation.on_cache(-> { Dev.monitoring? }) do |op|
    Dev.metrics.try do |metrics|
      metrics.record_cache(op.key, op.operation, op.store, op.duration_ms, op.hit, op.key_size, op.value_size, op.ttl, op.error)
    end
  end

  Instrumentation.on_component(-> { Dev.monitoring? }) do |event|
    Dev.metrics.try do |metrics|
      metrics.record_component(event.id, event.type, event.event, event.duration_ms, event.memory_before, event.memory_after, event.age)
    end
  end

  # Server errors are kept for the dashboard's Errors tab, in development only (the dashboard serves nowhere else).
  Instrumentation.on_exception(-> { Azu.current_config.env.development? }) do |report|
    ErrorStore.instance.record(report)
  end

  ExceptionPage.on_panels { |report| Dev::ExceptionSignals.panels(report) }

  # `azu/mail` deliveries, for the dashboard's Mail tab and the telemetry `azu dev` reads: who built the message and
  # the outcome, never the message.
  Instrumentation.on_mail(-> { Azu.current_config.env.development? }) do |event|
    Dev::MailStore.instance.record(event)
  end

  # Inbound mail of `azu/mailbox`, for the Mailbox tab and the telemetry: the provider, the mailbox and the outcome.
  Instrumentation.on_inbound_mail(-> { Azu.current_config.env.development? }) do |event|
    Dev::MailboxStore.instance.record(event)
  end

  # File operations of `azu/storage`, for the Storage tab and the telemetry: the service, the bytes and the outcome.
  Instrumentation.on_storage(-> { Azu.current_config.env.development? }) do |event|
    Dev::StorageStore.instance.record(event)
  end

  # Model calls (`Azu::LLM.call`), for the telemetry `azu dev` reads: the model, the prompt's digest, tokens and the
  # outcome, never the prompt or the answer.
  Instrumentation.on_llm(-> { Azu.current_config.env.development? }) do |event|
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
