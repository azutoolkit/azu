require "json"
require "./auth/principal"

module Azu
  # The seam between core and the optional subsystems (`require "azu/dev"`, APM integrations).
  #
  # Core code wraps what is worth measuring in `Instrumentation.cache` / `Instrumentation.component`
  # and announces the app lifecycle with `Instrumentation.prepare` / `.finalize`. With nobody
  # listening, or when every listener's `enabled` check says no, each call is a nil check and a plain
  # `yield`. Subscribers and hooks are registered at require time and only read afterwards, so they need
  # no locking. A subscriber or hook that raises is logged at debug level and never breaks the
  # operation it observes.
  module Instrumentation
    # One finished cache operation. `hit` is only set for `"get"`.
    record CacheOperation,
      key : String,
      operation : String,
      store : String,
      key_size : Int32,
      value_size : Int32?,
      ttl : Time::Span?,
      duration_ms : Float64,
      hit : Bool?,
      error : String?

    # One finished call through `Azu::Redis::Client#run`: *operation* is the caller's label, *client* the
    # `Azu::Redis::Config#name`, and *error* the message of the exception it ended with, if any.
    record RedisCommand,
      operation : String,
      client : String,
      duration_ms : Float64,
      error : String?

    # One finished component lifecycle step (`mount`, `unmount`, `refresh`, `event_handler:<name>`).
    record ComponentEvent,
      id : String,
      type : String,
      event : String,
      age : Time::Span,
      duration_ms : Float64,
      memory_before : Int64,
      memory_after : Int64

    # One finished HTTP request, reported after the response status is finalised.
    # `route_pattern` is the matched route's pattern (e.g. `"/users/:id"`), or `nil` when the request
    # did not match a route (`404`, `405`, or pre-routing `401`) so metrics labels stay bounded.
    record RequestEvent,
      method : String,
      route_pattern : String?,
      path : String,
      status : Int32,
      duration : Time::Span,
      request_id : String?

    # Outcome of an audited request.
    enum AuditOutcome
      Pending
      Succeeded
      Denied
      RateLimited
      Failed
    end

    # Structured audit event emitted for state-changing requests (and routes with `audit_action` / `audit_critical`).
    record AuditEvent,
      action : String?,
      method : String,
      route_pattern : String?,
      path : String,
      principal : Auth::Principal?,
      status : Int32,
      outcome : AuditOutcome,
      error_code : String?,
      duration : Time::Span,
      request_id : String?,
      client_address : String? = nil,
      # What else is known of it: for a session of the remote dashboard, who approved it and why.
      details : Hash(String, String) = {} of String => String do
      # The agent that made the request, when an agent made it (`Auth::Principal#agent?`).
      def agent_id : String?
        principal.as?(Auth::Agent).try(&.agent_id)
      end

      # The person the agent acted for, when it acted for one (`Auth::Agent#delegator`).
      def delegator_id : String?
        principal.as?(Auth::Agent).try(&.delegator).try(&.id)
      end
    end

    # One delivery attempt of `azu/mail`: who built the message and how it went. No address, subject or body.
    record MailEvent,
      origin : String,
      transport : String,
      recipients : Int32,
      delivered : Bool,
      error : String?,
      duration : Time::Span

    # One operation of `azu/storage` on a file: "upload", "download" or "delete", the name of the service, how many bytes
    # went through (nil for a deletion, and when it failed) and the class of the error it ended with. Also a program's work
    # on a file of that service: "transform" and "preview" with the bytes of the image they made, "analyze" with those of
    # the file. A download's duration has what its reader did with the content in it. No key, no file name, no address.
    record StorageEvent,
      operation : String,
      service : String,
      bytes : Int64?,
      error : String?,
      duration : Time::Span

    # One service `config.storage` knows: its name, its class, whether new files go there and whether files outlive the
    # process.
    record StorageService, name : String, kind : String, main : Bool, durable : Bool

    # What the tables of `azu/storage/cql` hold: files, their bytes, those nothing is attached to, and how many of the files
    # are variants.
    record StorageKept, files : Int64, bytes : Int64, unattached : Int64, variants : Int64 = 0_i64

    # What `azu/storage/variants`, `previews` and `analysis` need a program for, the one that was found, and the Debian
    # package that has it.
    record StorageTool, purpose : String, program : String?, package : String

    # Set with those modules; nil while the app loads none of them.
    class_property storage_tools : Proc(Array(StorageTool))? = nil

    # Set by `azu/storage`; nil while the app does not load it.
    class_property storage_services : Proc(Configuration, Array(StorageService))? = nil

    # Set by `azu/storage/cql`: asks the database. Nil while the app does not load it.
    class_property storage_kept : Proc(StorageKept)? = nil

    # A mail `azu/mailbox/cql` kept ("pending"), or that a mailbox was done with ("delivered", "bounced", "failed"): the
    # provider, the class of the mailbox (nil when no route took it) and the class of the error. No address, no subject.
    record InboundMailEvent,
      provider : String,
      mailbox : String?,
      status : String,
      error : String?,
      duration : Time::Span

    # What a route takes, in words ("an address", "a pattern", "a block", "every mail": the address itself is not here), and
    # the class of its mailbox.
    record InboundMailRoute, takes : String, mailbox : String

    # The routes in order, and whether new mails are queued (`azu/mailbox/joobq`).
    record InboundMailSetup, routes : Array(InboundMailRoute), queued : Bool

    # A kept mail, without what it says and for whom it is.
    record InboundMailRow, id : Int64, provider : String, mailbox : String?, status : String, byte_size : Int64, created_at : Time

    # What the tables hold: how many mails have each status, how many of them should have been processed by now, and the
    # newest ones.
    record InboundMailKept, counts : Hash(String, Int64), late : Int64, recent : Array(InboundMailRow)

    # Set by `azu/mailbox/cql`; nil while the app does not load it.
    class_property inbound_mail_setup : Proc(Configuration, InboundMailSetup)? = nil

    # Set by `Azu::Mailbox.bind`: asks the database.
    class_property inbound_mail_kept : Proc(InboundMailKept)? = nil

    # One model call made through `Azu::LLM.call`: the model, the SHA-256 of the prompt (never its text), the tokens
    # in and out when the call reported them, how long it took and how it ended (`outcome`: "ok", "error",
    # "replayed" when a retried run step got the answer it recorded the first time, or "stopped" when the caller ended it
    # before the answer was finished). No prompt, no answer.
    record LLMEvent,
      model : String,
      prompt_sha256 : String,
      tokens_in : Int64?,
      tokens_out : Int64?,
      duration : Time::Span,
      outcome : String,
      error : String?,
      request_id : String?,
      run_id : String?,
      step : String?

    # One feature flag as a development tool shows it: its definition, what decides it right now (`source`:
    # "environment", "switch", "rollout" or "default"), whether it is on for a request without a scope, and how
    # many scopes have a switch of their own. No scope ids.
    record FeatureFlag,
      name : String,
      description : String?,
      default : Bool,
      percentage : Int32?,
      source : String,
      active : Bool,
      scoped : Int32

    # Set by `azu/features`; nil while the app does not load it.
    class_property feature_flags : Proc(Array(FeatureFlag))? = nil

    # How a development tool changes the flags; set by `azu/features`.
    abstract class FeatureControl
      abstract def define(name : String, default : Bool, percentage : Int32?, description : String?) : Nil
      # On or off for everyone; nil forgets what was switched.
      abstract def switch(name : String, enabled : Bool?) : Nil

      # Forgets what this process remembers of a switch, so that the next look at the flag sees what other processes did.
      def refresh(name : String) : Nil
      end

      # Whether the other processes of the app see a switch too.
      def shared? : Bool
        true
      end
    end

    class_property feature_control : FeatureControl? = nil

    # What a mail preview shows (`azu/mail`'s `Mail::Preview`): the message a mailer built from example data. `problem`
    # is why it could not be sent as it is.
    record MailPreviewContent,
      headers : Array({String, String}),
      html : String?,
      text : String?,
      attachments : Array({String, String, Int32}),
      problem : String?

    # One preview: `UserMailer#welcome` and the block that builds its message anew.
    record MailPreview, name : String, build : Proc(MailPreviewContent)

    # Set by `azu/mail`; nil while the app does not load it.
    class_property mail_previews : Proc(Array(MailPreview))? = nil

    # A mail written in the dashboard's Mailbox tab: its parts, or the whole message in `raw`, whose recipient is `to` then.
    record InboundMailDraft, from : String, to : String, subject : String, text : String, raw : String

    # What came of processing one there: a sentence, and what the mailbox raised. For the person who asked, not for a log.
    record InboundMailRun, id : Int64, message : String, error : String? = nil

    # What that tab can do with inbound mail. `sends` says whether an answer would really be sent; `open` and `again` answer
    # nil for a mail that is not there, and `receive` raises `ArgumentError` for one that cannot be.
    record InboundMailTools,
      sends : Proc(Bool),
      open : Proc(Int64, MailPreviewContent?),
      receive : Proc(InboundMailDraft, InboundMailRun),
      again : Proc(Int64, InboundMailRun?)

    # Set by `Azu::Mailbox.bind`.
    class_property inbound_mail_tools : InboundMailTools? = nil

    # One durable run as a development tool shows it (`azu/runs`): its definition, its state, who started it and the
    # approval step it waits on. Names, states and errors only: never a run's input or output.
    record RunRow,
      id : String,
      name : String,
      status : String,
      actor : String?,
      agent : Bool,
      waiting : String?,
      error : String?,
      started_at : Int64?

    # Set by `azu/runs`: the newest runs, newest first. Nil while the app does not load it.
    class_property runs : Proc(Array(RunRow))? = nil

    # One thing an optional module or a library adds to the catalog of the development dashboard: a job, a schedule, a
    # mailer. `facts` is what is worth knowing about it, `links` what it is declared to use, each as the section and the
    # name of that entry. Names and settings only: the catalog is shown as it is.
    record CatalogEntry,
      name : String,
      facts : Hash(String, String) = {} of String => String,
      links : Array({String, String}) = [] of {String, String} do
      include JSON::Serializable
    end

    # The sections `catalog` added, in the order they were added.
    class_getter catalog_sections = {} of String => Proc(Configuration, Array(CatalogEntry))

    # Adds the section *name* ("jobs", "mailers") to the catalog. The block is asked each time the catalog is built, with
    # the configuration of the app it describes; a section of the same name is replaced.
    def self.catalog(name : String, &block : Configuration -> Array(CatalogEntry)) : Nil
      @@catalog_sections[name] = block
    end

    alias Hook = Configuration ->

    private record Subscription(T), enabled : Proc(Bool), callback : Proc(T, Nil)

    @@cache_subscriptions = [] of Subscription(CacheOperation)
    @@component_subscriptions = [] of Subscription(ComponentEvent)
    @@redis_subscriptions = [] of Subscription(RedisCommand)
    @@exception_subscriptions = [] of Subscription(ExceptionPage::Report)
    @@response_subscriptions = [] of Subscription(RequestEvent)
    @@audit_subscriptions = [] of Subscription(AuditEvent)
    @@mail_subscriptions = [] of Subscription(MailEvent)
    @@storage_subscriptions = [] of Subscription(StorageEvent)
    @@inbound_mail_subscriptions = [] of Subscription(InboundMailEvent)
    @@llm_subscriptions = [] of Subscription(LLMEvent)
    @@query_subscriptions = [] of Subscription(QueryMetric)
    @@transaction_subscriptions = [] of Subscription(TransactionMetric)
    @@job_subscriptions = [] of Subscription(JobMetric)
    @@prepare_hooks = [] of Hook
    @@finalize_hooks = [] of Hook

    # Listens to finished cache operations. `enabled` is asked before each operation; while it
    # answers false the operation is not reported to it (and not timed when no subscriber is enabled).
    def self.on_cache(enabled : Proc(Bool) = -> { true }, &block : CacheOperation ->) : Nil
      @@cache_subscriptions << Subscription(CacheOperation).new(enabled, ->(op : CacheOperation) { block.call(op); nil })
    end

    # Listens to finished component steps; see `on_cache` for `enabled`.
    def self.on_component(enabled : Proc(Bool) = -> { true }, &block : ComponentEvent ->) : Nil
      @@component_subscriptions << Subscription(ComponentEvent).new(enabled, ->(event : ComponentEvent) { block.call(event); nil })
    end

    # Listens to finished Redis calls (count them, time them, count errors); see `on_cache` for `enabled`.
    def self.on_redis(enabled : Proc(Bool) = -> { true }, &block : RedisCommand ->) : Nil
      @@redis_subscriptions << Subscription(RedisCommand).new(enabled, ->(command : RedisCommand) { block.call(command); nil })
    end

    # Listens to requests that failed with a server error (an unexpected exception or a 5xx `Response::Error`), with
    # the triage the exception page shows (`ExceptionPage::Report`). The dev dashboard keeps them; an error tracker
    # can forward them. See `on_cache` for `enabled`.
    def self.on_exception(enabled : Proc(Bool) = -> { true }, &block : ExceptionPage::Report ->) : Nil
      @@exception_subscriptions << Subscription(ExceptionPage::Report).new(enabled, ->(report : ExceptionPage::Report) { block.call(report); nil })
    end

    # Whether an enabled subscriber listens to exceptions, so the report is worth building.
    def self.exception? : Bool
      active?(@@exception_subscriptions)
    end

    # Reports a failed request to the enabled exception subscribers.
    def self.exception(report : ExceptionPage::Report) : Nil
      notify(@@exception_subscriptions, report)
    end

    # Listens to finished HTTP responses (`RequestEvent`).
    def self.on_response(enabled : Proc(Bool) = -> { true }, &block : RequestEvent ->) : Nil
      @@response_subscriptions << Subscription(RequestEvent).new(enabled, ->(event : RequestEvent) { block.call(event); nil })
    end

    # Whether any global response subscriber is enabled.
    def self.response? : Bool
      active?(@@response_subscriptions)
    end

    # Reports a finished HTTP response to enabled global subscribers.
    def self.report_response(event : RequestEvent) : Nil
      notify(@@response_subscriptions, event)
    end

    # Listens to structured audit events (`AuditEvent`).
    def self.on_audit(enabled : Proc(Bool) = -> { true }, &block : AuditEvent ->) : Nil
      @@audit_subscriptions << Subscription(AuditEvent).new(enabled, ->(event : AuditEvent) { block.call(event); nil })
    end

    # Whether any global audit subscriber is enabled.
    def self.audit? : Bool
      active?(@@audit_subscriptions)
    end

    # Reports an audit event to enabled global subscribers, swallowing listener exceptions.
    def self.report_audit(event : AuditEvent) : Nil
      notify(@@audit_subscriptions, event)
    end

    # Reports an audit event without swallowing listener exceptions (used for `audit_critical: true` pre-action checks).
    def self.report_audit!(event : AuditEvent) : Nil
      @@audit_subscriptions.each do |subscription|
        subscription.callback.call(event) if enabled?(subscription)
      end
    end

    # Listens to mail deliveries (`MailEvent`, reported by `azu/mail`); see `on_cache` for `enabled`.
    def self.on_mail(enabled : Proc(Bool) = -> { true }, &block : MailEvent ->) : Nil
      @@mail_subscriptions << Subscription(MailEvent).new(enabled, ->(event : MailEvent) { block.call(event); nil })
    end

    # Whether any mail subscriber is enabled.
    def self.mail? : Bool
      active?(@@mail_subscriptions)
    end

    # Reports a delivery attempt to the enabled mail subscribers.
    def self.report_mail(event : MailEvent) : Nil
      notify(@@mail_subscriptions, event)
    end

    # Listens to file operations (`StorageEvent`, reported by `azu/storage`); see `on_cache` for `enabled`.
    def self.on_storage(enabled : Proc(Bool) = -> { true }, &block : StorageEvent ->) : Nil
      @@storage_subscriptions << Subscription(StorageEvent).new(enabled, ->(event : StorageEvent) { block.call(event); nil })
    end

    # Whether any storage subscriber is enabled.
    def self.storage? : Bool
      active?(@@storage_subscriptions)
    end

    # Reports a file operation to the enabled storage subscribers.
    def self.report_storage(event : StorageEvent) : Nil
      notify(@@storage_subscriptions, event)
    end

    # Listens to inbound mail (`InboundMailEvent`, reported by `azu/mailbox/cql`); see `on_cache` for `enabled`.
    def self.on_inbound_mail(enabled : Proc(Bool) = -> { true }, &block : InboundMailEvent ->) : Nil
      @@inbound_mail_subscriptions << Subscription(InboundMailEvent).new(enabled, ->(event : InboundMailEvent) { block.call(event); nil })
    end

    # Reports an inbound mail to the enabled subscribers.
    def self.report_inbound_mail(event : InboundMailEvent) : Nil
      notify(@@inbound_mail_subscriptions, event)
    end

    # Listens to model calls (`LLMEvent`, reported by `Azu::LLM.call`); see `on_cache` for `enabled`.
    def self.on_llm(enabled : Proc(Bool) = -> { true }, &block : LLMEvent ->) : Nil
      @@llm_subscriptions << Subscription(LLMEvent).new(enabled, ->(event : LLMEvent) { block.call(event); nil })
    end

    # Whether any model-call subscriber is enabled.
    def self.llm? : Bool
      active?(@@llm_subscriptions)
    end

    # Reports a model call to the enabled subscribers.
    def self.report_llm(event : LLMEvent) : Nil
      notify(@@llm_subscriptions, event)
    end

    # Listens to finished SQL statements, as `QueryStore` keeps them (an integration such as `azu/cql` records them).
    # The block runs in the fiber that ran the statement, right after it; see `on_cache` for `enabled`.
    def self.on_query(enabled : Proc(Bool) = -> { true }, &block : QueryMetric ->) : Nil
      @@query_subscriptions << Subscription(QueryMetric).new(enabled, ->(query : QueryMetric) { block.call(query); nil })
    end

    # Reports a finished statement to the enabled subscribers.
    def self.report_query(query : QueryMetric) : Nil
      notify(@@query_subscriptions, query)
    end

    # Listens to database transactions that were committed or rolled back; see `on_query`.
    def self.on_transaction(enabled : Proc(Bool) = -> { true }, &block : TransactionMetric ->) : Nil
      @@transaction_subscriptions << Subscription(TransactionMetric).new(enabled, ->(transaction : TransactionMetric) { block.call(transaction); nil })
    end

    # Reports a finished transaction to the enabled subscribers.
    def self.report_transaction(transaction : TransactionMetric) : Nil
      notify(@@transaction_subscriptions, transaction)
    end

    # Listens to every state a background job reaches in this process, as `JobStore` keeps it. For `running`,
    # `completed` and `failed` the block runs in the fiber that runs the job; see `on_cache` for `enabled`.
    def self.on_job(enabled : Proc(Bool) = -> { true }, &block : JobMetric ->) : Nil
      @@job_subscriptions << Subscription(JobMetric).new(enabled, ->(job : JobMetric) { block.call(job); nil })
    end

    # Reports a job's new state to the enabled subscribers.
    def self.report_job(job : JobMetric) : Nil
      notify(@@job_subscriptions, job)
    end

    # Runs when `Configuration#prepare` starts what an app needs to run.
    def self.on_prepare(&hook : Hook) : Nil
      @@prepare_hooks << hook
    end

    # Runs when a `Configuration` is garbage collected.
    def self.on_finalize(&hook : Hook) : Nil
      @@finalize_hooks << hook
    end

    def self.prepare(config : Configuration) : Nil
      run_hooks(@@prepare_hooks, config)
    end

    def self.finalize(config : Configuration) : Nil
      run_hooks(@@finalize_hooks, config)
    end

    # For specs: runs the block with no subscribers and hooks registered, then restores the previous ones.
    def self.isolate(&)
      saved = {
        @@cache_subscriptions,
        @@component_subscriptions,
        @@redis_subscriptions,
        @@exception_subscriptions,
        @@response_subscriptions,
        @@audit_subscriptions,
        @@prepare_hooks,
        @@finalize_hooks,
        @@mail_subscriptions,
        @@storage_subscriptions,
        @@inbound_mail_subscriptions,
        @@llm_subscriptions,
        @@query_subscriptions,
        @@transaction_subscriptions,
        @@job_subscriptions,
      }
      @@cache_subscriptions = [] of Subscription(CacheOperation)
      @@component_subscriptions = [] of Subscription(ComponentEvent)
      @@redis_subscriptions = [] of Subscription(RedisCommand)
      @@exception_subscriptions = [] of Subscription(ExceptionPage::Report)
      @@response_subscriptions = [] of Subscription(RequestEvent)
      @@audit_subscriptions = [] of Subscription(AuditEvent)
      @@mail_subscriptions = [] of Subscription(MailEvent)
      @@storage_subscriptions = [] of Subscription(StorageEvent)
      @@inbound_mail_subscriptions = [] of Subscription(InboundMailEvent)
      @@llm_subscriptions = [] of Subscription(LLMEvent)
      @@query_subscriptions = [] of Subscription(QueryMetric)
      @@transaction_subscriptions = [] of Subscription(TransactionMetric)
      @@job_subscriptions = [] of Subscription(JobMetric)
      @@prepare_hooks = [] of Hook
      @@finalize_hooks = [] of Hook
      begin
        yield
      ensure
        @@cache_subscriptions, @@component_subscriptions, @@redis_subscriptions, @@exception_subscriptions, @@response_subscriptions, @@audit_subscriptions, @@prepare_hooks, @@finalize_hooks, @@mail_subscriptions, @@storage_subscriptions, @@inbound_mail_subscriptions, @@llm_subscriptions, @@query_subscriptions, @@transaction_subscriptions, @@job_subscriptions = saved
      end
    end

    # Times the block and reports it to the enabled subscribers, also when it raises.
    def self.cache(key : String, operation : String, store : String, key_size : Int32 = 0,
                   value_size : Int32? = nil, ttl : Time::Span? = nil, &)
      subscribers = @@cache_subscriptions
      return yield unless active?(subscribers)

      started = Time.instant
      hit : Bool? = nil
      error : String? = nil
      begin
        result = yield
        hit = !result.nil? if operation == "get"
        result
      rescue ex
        error = ex.message || ex.class.name
        raise ex
      ensure
        notify(subscribers, CacheOperation.new(key, operation, store, key_size, value_size, ttl,
          (Time.instant - started).total_milliseconds, hit, error))
      end
    end

    # Times the block and reports it to the enabled subscribers, also when it raises.
    def self.redis(operation : String, client : String, &)
      subscribers = @@redis_subscriptions
      return yield unless active?(subscribers)

      started = Time.instant
      error : String? = nil
      begin
        yield
      rescue ex
        error = ex.message || ex.class.name
        raise ex
      ensure
        notify(subscribers, RedisCommand.new(operation, client, (Time.instant - started).total_milliseconds, error))
      end
    end

    # Times the block and reports it to the enabled subscribers when it completes.
    def self.component(id : String, type : String, event : String, mounted_at : Time, &)
      subscribers = @@component_subscriptions
      return yield unless active?(subscribers)

      started = Time.instant
      memory_before = GC.stats.heap_size.to_i64
      result = yield
      notify(subscribers, ComponentEvent.new(id, type, event, Time.utc - mounted_at,
        (Time.instant - started).total_milliseconds, memory_before, GC.stats.heap_size.to_i64))
      result
    end

    private def self.active?(subscriptions : Array(Subscription(T))) : Bool forall T
      subscriptions.any? { |subscription| enabled?(subscription) }
    end

    private def self.enabled?(subscription : Subscription) : Bool
      safely { subscription.enabled.call } == true
    end

    private def self.notify(subscriptions : Array(Subscription(T)), event : T) : Nil forall T
      subscriptions.each { |subscription| safely { subscription.callback.call(event) } if enabled?(subscription) }
    end

    private def self.run_hooks(hooks : Array(Hook), config : Configuration) : Nil
      hooks.each { |hook| safely { hook.call(config) } }
    end

    private def self.safely(&)
      yield
    rescue ex
      Log.for("azu.instrumentation").debug(exception: ex) { "Instrumentation callback failed" }
      nil
    end
  end
end
