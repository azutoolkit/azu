require "../../azu"
require "./development_tools"
require "./performance_monitor"
require "./cql_runner"
require "./trace"

module Azu
  class Configuration
    # Request monitoring, cache and component metrics. Off unless `PERFORMANCE_MONITORING=true`.
    property? performance_enabled : Bool = ENV.fetch("PERFORMANCE_MONITORING", "false") == "true"
    # The profiler and memory monitor follow `PERFORMANCE_PROFILING` / `PERFORMANCE_MEMORY_MONITORING`,
    # and are on in development when the variable is not set.
    property performance_profiling_enabled : Bool? = ENV["PERFORMANCE_PROFILING"]?.presence.try(&.== "true")
    property performance_memory_monitoring : Bool? = ENV["PERFORMANCE_MEMORY_MONITORING"]?.presence.try(&.== "true")

    def performance_profiling_enabled? : Bool
      @performance_profiling_enabled.nil? ? env.development? : @performance_profiling_enabled == true
    end

    def performance_memory_monitoring? : Bool
      @performance_memory_monitoring.nil? ? env.development? : @performance_memory_monitoring == true
    end

    # The memory monitor is process-wide: it is stopped only by the configuration that started it, not
    # when some other configuration (a second app, a spec) is collected.
    property? memory_monitor_started : Bool = false

    @performance_monitor : Handler::PerformanceMonitor? = nil

    # Shares the instance held by the handler chain.
    setter performance_monitor : Handler::PerformanceMonitor?

    # The monitor is only created once `performance_enabled?` is on.
    def performance_monitor : Handler::PerformanceMonitor?
      @performance_monitor || (performance_enabled? ? (@performance_monitor = Handler::PerformanceMonitor.new) : nil)
    end

    # The dashboard's CQL Runner tab: whether it is offered, and which files define the app's models.
    getter cql_runner : Dev::CQLRunner::Settings = Dev::CQLRunner::Settings.new

    # What the traces of requests and jobs keep (`Dev::Traces`, development only).
    getter traces : Dev::TraceSettings = Dev::TraceSettings.new

    def development_tools
      DevelopmentTools
    end
  end
end
