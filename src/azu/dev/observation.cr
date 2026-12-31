require "../query_store"
require "../job_store"
require "../redaction"
require "../exception_page"
require "./error_store"
require "./trace"
require "./seen"
require "./mail_store"
require "./storage_store"
require "./mailbox_store"
require "./llm_store"

module Azu
  module Dev
    # Whether the dashboard's stores are filled. In development they always are. Elsewhere nothing is kept, unless a
    # module that shows the dashboard to somebody else's machine turned `Observation` on: then server errors and
    # background jobs are kept, and requests, statements, traces and the rest while somebody is watching. All of it goes
    # through `Redaction` first.
    #
    # Nothing here reads the environment or a setting: `azu/dev/remote` decides, and `require "azu/dev"` alone leaves it off.
    module Observation
      @@enabled = Atomic(Bool).new(false)
      @@watching = Atomic(Int32).new(0)
      @@lock = Mutex.new

      # Keep errors and jobs from now on.
      def self.enable : Nil
        @@lock.synchronize do
          QueryStore.instance.redact = JobStore.instance.redact = true unless Azu.current_config.env.development?
          monitor_requests(false)
          @@enabled.set(true)
        end
      end

      def self.enabled? : Bool
        @@enabled.get
      end

      # Keep nothing outside development, and forget what was kept.
      def self.disable : Nil
        @@lock.synchronize do
          @@enabled.set(false)
          @@watching.set(0)
          collect_queries(false)
          monitor_requests(false)
          QueryStore.instance.redact = JobStore.instance.redact = false
          forget
          ErrorStore.instance.clear unless Azu.current_config.env.development?
        end
      end

      # Somebody opened the dashboard. *call_sites* also notes the line of the app that sent each statement, which walks
      # the stack every time.
      def self.watch(call_sites : Bool = false) : Nil
        @@lock.synchronize do
          raise ArgumentError.new("Observation is off") unless enabled?
          @@watching.add(1)
          collect_queries(true, call_sites)
          monitor_requests(true)
        end
      end

      # They left. What was collected for the last one is forgotten.
      def self.unwatch : Nil
        @@lock.synchronize do
          return if @@watching.get.zero?
          next unless @@watching.sub(1) == 1
          collect_queries(false)
          monitor_requests(false)
          forget
        end
      end

      def self.watching? : Bool
        @@watching.get > 0
      end

      private def self.collect_queries(on : Bool, call_sites : Bool = false) : Nil
        store = QueryStore.instance
        store.collecting = on
        store.call_sites = on && (call_sites || store.call_sites?)
      end

      # A monitor that nobody reads costs the requests nothing.
      private def self.monitor_requests(on : Bool) : Nil
        config = Azu.current_config
        return if config.env.development? || config.performance_enabled?
        config.performance_monitor.try(&.metrics.enabled = on)
      end

      # What an app keeps for itself (`database.instrument`, `PERFORMANCE_MONITORING`) stays.
      private def self.forget : Nil
        config = Azu.current_config
        return if config.env.development?
        QueryStore.instance.clear unless config.database.instrument?
        config.performance_monitor.try(&.metrics.clear) unless config.performance_enabled?
        {TraceStore, MailStore, StorageStore, MailboxStore, LLMStore, Seen}.each(&.instance.clear)
      end
    end

    # Whether requests, statements, traces and the rest are kept now.
    def self.observing? : Bool
      Azu.current_config.env.development? || Observation.watching?
    end

    # Whether server errors are kept now.
    def self.keeping_errors? : Bool
      Azu.current_config.env.development? || Observation.enabled?
    end

    # Whether what is kept goes through `Redaction`.
    def self.redacting? : Bool
      Observation.enabled? && !Azu.current_config.env.development?
    end

    # *report* with the class, the frames, the path and the cleaned message only: no parameter, header, cookie or client,
    # and no panel or hint, which can have any of it.
    def self.redacted(report : ExceptionPage::Report) : ExceptionPage::Report
      request = report.request
      none = [] of {String, String}
      info = ExceptionPage::RequestInfo.new(request.id.try { |id| Redaction.id(id) }, request.method, Redaction.path(request.path), request.route,
        request.elapsed_ms, nil, nil, nil, none, none, none, none, none)
      causes = report.causes.map { |cause| ExceptionPage::Cause.new(cause.exception_class, Redaction.text(cause.message), cause.location) }
      ExceptionPage::Report.new(report.status, report.exception_class, Redaction.text(report.message), report.frames, causes, info, report.error_id)
    end
  end
end
