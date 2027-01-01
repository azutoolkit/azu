require "./error_format"
require "log"
require "http/server/handler"
require "openssl"
require "./environment"
require "./router"
require "./templates"
require "./log_format"
require "./cache"
require "./instrumentation"
require "./spark/configuration"

module Azu
  # Holds all the configuration properties for your Azu Application
  #
  # Azu expects configurations to be loaded from environment variables
  # for local development it is recommended to use `.env` files to store
  # your development configuration properties.
  #
  #
  # A module that includes `Azu` configures the global one, `Azu::CONFIG`; an `Azu::App` has its own (`app.config`):
  #
  # ```
  # module MyApp
  #   include Azu
  #
  #   configure do |c|
  #     c.port = 4000
  #     c.host = "localhost"
  #     c.port_reuse = true
  #     c.log = Log.for("My Awesome App")
  #     c.env = Azu::Environment::Development
  #     c.template_hot_reload = true
  #     c.templates.path = "./templates" # adds a directory to the search path
  #     c.templates.error_path = "./error_templates"
  #     c.upload.max_file_size = 10_485_760_u64
  #     c.upload.temp_dir = "/tmp/uploads"
  #     c.cache_config.enabled = true
  #     c.cache_config.store = "memory"
  #     c.cache_config.max_size = 1000
  #   end
  # end
  # ```
  class Configuration
    private TEMPLATES_PATH = "../../templates"
    # Where Azu's own error pages live in the source tree. Resolved at compile time, so it does not depend on the
    # working directory; it may not exist at run time (a deployed binary), where `Templates::BUILTIN` serves them.
    private ERROR_TEMPLATE = {{ "#{__DIR__}/templates" }}

    property log : Log = Log.for("Azu")

    property port : Int32 = Env.int("PORT", 4000)

    # How long a stopping server waits for requests in flight before giving up on them.
    property shutdown_timeout : Time::Span = Math.max(ENV["SHUTDOWN_TIMEOUT"]?.try(&.to_i?) || 30, 0).seconds
    property? port_reuse : Bool = ENV.fetch("PORT_REUSE", "true") == "true"
    # The threads that serve connections, each connection on one of them (`SERVER_THREADS`). With 1 the server runs on
    # the thread it listens on. With more, handlers of different connections run at the same time: what they share
    # needs a lock. More than two hardly help where responses are small, as they share one garbage collector: to use all
    # cores, start several processes (`port_reuse?`).
    property threads : Int32 = Env.int("SERVER_THREADS", 1)
    # The address the server binds. Unless `HOST` or `host=` set one, it is `127.0.0.1` in development, so a
    # forgotten `CRYSTAL_ENV` (unset means development) does not put the debug pages on every interface, and
    # `0.0.0.0` in every other environment. An explicit value is always kept, `0.0.0.0` included.
    @host : String? = Env.fetch?("HOST")

    def host : String
      @host || (env.development? ? LOOPBACK_HOST : ANY_HOST)
    end

    def host=(host : String?) : String?
      @host = host.presence
    end

    # The host as `HOST` or `host=` set it, nil while the environment's default applies (`host` answers that default).
    # What a spec saves and restores, so restoring `host` itself would not pin the default.
    def configured_host : String?
      @host
    end

    # True when `host` was not set by `HOST` or `host=` and is the development default.
    def host_from_default? : Bool
      @host.nil? && env.development?
    end

    # True when the address is only reachable from the machine itself.
    def loopback_host? : Bool
      address = host
      address == "localhost" || address == "::1" || address == "[::1]" || address.starts_with?("127.")
    end

    # Files a container runtime leaves in the container: Docker's and Podman's.
    CONTAINER_MARKERS = ["/.dockerenv", "/run/.containerenv"]

    def self.container_detected?(markers : Array(String) = CONTAINER_MARKERS) : Bool
      markers.any? { |marker| File.exists?(marker) } || !ENV["KUBERNETES_SERVICE_HOST"]?.presence.nil?
    end

    # Whether the process looks containerised (Docker, Podman or Kubernetes). Detected when the configuration is built;
    # a spec or a container runtime Azu cannot recognise sets it.
    property? container : Bool = Configuration.container_detected?

    LOOPBACK_HOST = "127.0.0.1"
    ANY_HOST      = "0.0.0.0"

    @env : Environment = Environment.parse(Env.environment)
    @env_from_default : Bool = Env.fetch?("CRYSTAL_ENV").nil?

    getter env : Environment

    def env=(@env : Environment) : Environment
      @env_from_default = false
      @env
    end

    # True while the environment is the one Azu falls back to (development) because `CRYSTAL_ENV` is not set and
    # the app did not choose one.
    def env_from_default? : Bool
      @env_from_default
    end

    # Logs, when the environment is the default, that it is, and where the server will listen. `App#start` calls it.
    def announce_default_environment : Nil
      return unless env_from_default?
      log.info { "CRYSTAL_ENV not set, running in #{env.to_s.downcase}, listening on #{host}" }
    end

    # The server cannot start as configured; the message says what to set.
    class BootError < Exception
    end

    # Set to `true` to serve the development pages on every interface with `CRYSTAL_ENV` unset (`check_bind_host`).
    ALLOW_DEV_ON_ANY_HOST = "AZU_ALLOW_DEV_ON_ANY_HOST"

    # The two ways the bind address surprises. A loopback address inside a container (nothing outside it can
    # connect: the usual cause is the development default, fixed by `HOST=0.0.0.0`) is a warning. The development
    # pages (the exception page with its backtraces and request data, the dev dashboard) served on every interface
    # because `CRYSTAL_ENV` was never set is a `BootError`: a container or a server that forgot to set the environment
    # must not publish them. `AZU_ALLOW_DEV_ON_ANY_HOST=true` turns that into a warning, for a development machine
    # that serves its network on purpose. `App#start` calls it before it binds.
    def check_bind_host : Nil
      if loopback_host? && container?
        origin = host_from_default? ? "the development default" : "the configured host"
        log.warn { "listening on #{host} (#{origin}) inside a container: connections from outside the container are refused. Set HOST=0.0.0.0 to accept them" }
      elsif env_from_default? && !loopback_host?
        message = "CRYSTAL_ENV is not set, so this is a development server, and it listens on #{host}: the development dashboard and debug pages would be served on every interface. Set CRYSTAL_ENV (production, staging, ...) or bind 127.0.0.1"
        raise BootError.new("#{message}; #{ALLOW_DEV_ON_ANY_HOST}=true serves them anyway") unless allow_dev_on_any_host?
        log.warn { "#{message} (#{ALLOW_DEV_ON_ANY_HOST} is set, serving them)" }
      end
    end

    # The old name of `check_bind_host`.
    @[Deprecated("Use `check_bind_host` (or `check_boot`), which raises for the development pages on a public host")]
    def warn_about_bind_host : Nil
      check_bind_host
    end

    private def allow_dev_on_any_host? : Bool
      Env.bool(ALLOW_DEV_ON_ANY_HOST, false)
    rescue error : Env::InvalidError
      raise BootError.new(error.message.to_s)
    end

    # TLS needs both files: one without the other used to mean plain HTTP, silently. `App#start` calls it before it binds.
    def check_tls_files : Nil
      return if ssl_cert.empty? == ssl_key.empty?

      set, unset = ssl_cert.empty? ? {"SSL_KEY", "SSL_CERT"} : {"SSL_CERT", "SSL_KEY"}
      raise BootError.new("#{set} is set but #{unset} is not: set both to serve TLS, or neither to serve plain HTTP")
    end

    # Whether this configuration's environment, or `CRYSTAL_ENV`, is strict (`Azu::Env.strict_environments`).
    def strict_environment? : Bool
      Env.strict? || Env.strict?(env.to_s)
    end

    # The WebSocket limits must be able to work: a subscription cap of at least one, and an idle timeout the heartbeat
    # can judge (at least two server pings, so a silent but healthy peer has answered one before it is closed).
    def check_websocket_limits : Nil
      raise BootError.new("websocket.max_subscriptions must be at least 1, not #{websocket.max_subscriptions}") if websocket.max_subscriptions < 1
      raise BootError.new("websocket.outbox_capacity must be at least 1, not #{websocket.outbox_capacity}") if websocket.outbox_capacity < 1
      if (idle = websocket.idle_timeout) && (ping = websocket.ping_interval) && idle < ping * 2
        raise BootError.new("websocket.idle_timeout (#{idle.total_seconds.to_i}s) must be at least twice websocket.ping_interval (#{ping.total_seconds.to_i}s): a peer is pinged before it is given up")
      end
    end

    # At least one thread, and only one in a program built without them.
    def check_threads : Nil
      raise BootError.new("threads (SERVER_THREADS) must be at least 1, not #{threads}") if threads < 1
      return if threads == 1 || FiberThread::SELECTABLE
      raise BootError.new("threads (SERVER_THREADS) is #{threads}, but this program was built with -Dwithout_mt or -Dpreview_mt, which can serve on one only")
    end

    # Everything that must hold before the server binds, in the order a deployment meets it: the bind address, the
    # TLS files, the WebSocket limits, the threads, the auth/authorization contract, then the variables the app registered with
    # `Azu::Env.require_at_boot` (an error in a strict environment, a warning elsewhere). `App#start` calls it;
    # an app embedding its own server can too.
    def check_boot : Nil
      check_bind_host
      check_tls_files
      check_websocket_limits
      check_threads
      check_auth_boot!
      Env.check_required_at_boot!(strict_environment?)
      Infrastructure.check_boot!(strict_environment?)
    end

    def self.hot_reload_default
      env = Env.environment
      env == "development" || env == "test" || env == "pipeline"
    end

    @template_hot_reload : Bool = ENV.fetch("TEMPLATE_HOT_RELOAD", Configuration.hot_reload_default.to_s) == "true"
    # Template names not preloaded at boot (see `Templates#preload_ignore`); `TEMPLATE_PRELOAD_IGNORE` takes a comma separated
    # list (`TEMPLATE_COMPILE_IGNORE`, its name in 0.5.113 to 0.5.133, now deprecated, is read when it is not set).
    @template_preload_ignore : Array(String) = ENV.fetch("TEMPLATE_PRELOAD_IGNORE") { ENV.fetch("TEMPLATE_COMPILE_IGNORE", "") }
      .split(',').map(&.strip).reject(&.empty?)

    def template_hot_reload? : Bool
      @template_hot_reload
    end

    # Also applies to the templates of this configuration when they were built already.
    def template_hot_reload=(enabled : Bool)
      @template_hot_reload = enabled
      @templates.try(&.hot_reload = enabled)
    end

    # Escape `{{ }}` output of `.jinja`, `.j2` and string templates like `.html` (default). `TEMPLATE_AUTOESCAPE=false`
    # turns it off; any other value keeps it on. `| safe` marks a value as markup without turning it off.
    @template_autoescape_env : String? = ENV["TEMPLATE_AUTOESCAPE"]?
    @template_autoescape_set = false
    @template_autoescape : Bool = ENV.fetch("TEMPLATE_AUTOESCAPE", "true") != "false"

    # Warns that autoescape is off (every `{{ }}` of a `.jinja` page is then raw HTML), or that `TEMPLATE_AUTOESCAPE`
    # holds a value that is neither "true" nor "false" and so left it on. `App#start` calls it.
    def warn_about_template_autoescape : Nil
      value = @template_autoescape_set ? nil : @template_autoescape_env # the setter overrides the variable
      if !template_autoescape?
        log.warn { "template_autoescape is off: {{ }} output of .jinja and .j2 templates is not escaped, so every unescaped user value is an XSS hole. Turn it on again, or escape with `| e`" }
      elsif value && !value.empty? && value != "true"
        log.warn { "TEMPLATE_AUTOESCAPE=#{value.inspect} is not recognised (only \"true\" and \"false\" are); autoescape stays on" }
      end
    end

    def template_autoescape? : Bool
      @template_autoescape
    end

    # Also applies to the templates of this configuration when they were built already.
    def template_autoescape=(enabled : Bool)
      @template_autoescape = enabled
      @template_autoescape_set = true
      @templates.try(&.autoescape = enabled)
    end

    getter template_preload_ignore : Array(String)

    def template_preload_ignore=(patterns : Array(String))
      @template_preload_ignore = patterns
      @templates.try(&.preload_ignore = patterns)
    end

    @[Deprecated("Use `template_preload_ignore`.")]
    def template_compile_ignore : Array(String)
      template_preload_ignore
    end

    @[Deprecated("Use `template_preload_ignore=`.")]
    def template_compile_ignore=(patterns : Array(String))
      self.template_preload_ignore = patterns
    end

    # The reverse proxies in front of the app, as IP addresses and CIDR blocks (`TRUSTED_PROXIES`, comma separated).
    # Only a request whose connection comes from one of them has its `X-Forwarded-For`, `X-Forwarded-Proto` and
    # `X-Forwarded-Host` believed, by the template variables (`client_ip`, `secure`, `current_url`) and by
    # `Handler::Throttle`, CSRF, WebSocket origin checks and automatic HSTS. Empty by default: nothing a client sends is believed.
    # The list is parsed when it is set (here, from the environment, or by `trusted_proxies=`): an entry that is not
    # an address or block, or a block that is every address, raises `ArgumentError` then, not on a request. The
    # reader answers a copy: assign a new list to change it (`config.trusted_proxies = config.trusted_proxies + [...]`),
    # a handler built before the change keeps the list it was built with.
    @trusted_proxies : Array(String) = Configuration.trusted_proxies_from_env
    @trusted_proxy_networks : Handler::ClientAddress::Networks = Handler::ClientAddress::Networks.parse(Configuration.trusted_proxies_from_env, "TRUSTED_PROXIES", catch_all: false)

    # :nodoc:
    def self.trusted_proxies_from_env : Array(String)
      ENV.fetch("TRUSTED_PROXIES", "").split(',').map(&.strip).reject(&.empty?)
    end

    def trusted_proxies : Array(String)
      @trusted_proxies.dup
    end

    def trusted_proxies=(entries : Array(String)) : Array(String)
      networks = Handler::ClientAddress::Networks.parse(entries, "trusted_proxies", catch_all: false)
      @trusted_proxies = entries.dup
      @trusted_proxy_networks = networks # one reference, replaced whole: a reader sees the old list or the new, never half
      entries
    end

    # `trusted_proxies`, parsed.
    def trusted_proxy_networks : Handler::ClientAddress::Networks
      @trusted_proxy_networks
    end

    # Where people reach the app, for links that leave it (`PUBLIC_URL`, `https://example.com` or
    # `https://example.com/app`): what `Azu.absolute_url` and the `absolute_url()` template function start with. A
    # mail or a signed link must not take its host from a request, whose `Host` the client chooses.
    getter public_url : String? = Env.fetch?("PUBLIC_URL").try { |value| Configuration.checked_public_url(value) }

    def public_url=(value : String?) : String?
      @public_url = value.try { |url| Configuration.checked_public_url(url) }
    end

    # :nodoc:
    def self.checked_public_url(value : String) : String
      uri = URI.parse(value.strip)
      if !uri.scheme.in?("http", "https") || uri.host.presence.nil? || uri.query || uri.fragment || uri.user
        raise ArgumentError.new("PUBLIC_URL (config.public_url) is an address like https://example.com, without a query, fragment or user name")
      end
      value.strip.rstrip('/')
    rescue URI::Error
      raise ArgumentError.new("PUBLIC_URL (config.public_url) is not an address")
    end

    # *path* as a full address below `public_url`; an `http(s)` address is returned as it is. Without `public_url` it
    # is the local address in development and tests, and an error in a strict environment.
    def absolute_url(path : String) : String
      return path if path.matches?(/\Ahttps?:\/\//i)
      raise ArgumentError.new("absolute_url takes a path that starts with /, got #{path.inspect}") unless path.starts_with?('/')
      base = public_url
      if base.nil?
        raise ArgumentError.new("Set PUBLIC_URL (config.public_url), for example https://example.com: links that leave the app start with it") if strict_environment?
        base = "http://localhost:#{port}"
      end
      "#{base}#{path}"
    end

    property ssl_cert : String = ENV.fetch("SSL_CERT", "")
    property ssl_key : String = ENV.fetch("SSL_KEY", "")
    property ssl_ca : String = ENV.fetch("SSL_CA", "")
    property ssl_mode : String = ENV.fetch("SSL_MODE", "none")

    @router = Router.new

    # The router of this configuration. The global `Azu::CONFIG` first takes the routes the endpoint
    # macros declared since it was last read (see `DeclaredEndpoints`).
    def router : Router
      DeclaredEndpoints.apply_to(@router) if same?(CONFIG)
      @router
    end

    # How template helpers and the session CSRF token store reach the session library (see `SessionAdapter`).
    property session_adapter : SessionAdapter? = nil

    # The shape of validation failures: an RFC 7807 problem body (labelled `application/problem+json` only for a client that names it in `Accept`), `Envelope`, or the pre-0.6 `Legacy` body.
    property error_format : ErrorFormat = ErrorFormat::Problem

    # Configuration for `ErrorFormat::Envelope` (`wrapper_key`, `validation_mode`, `renderer`).
    getter error_envelope : ErrorEnvelopeConfiguration = ErrorEnvelopeConfiguration.new

    # Custom error renderer proc `(HTTP::Server::Context, Response::Error) -> Nil`, delegating to `error_envelope.renderer`.
    def error_renderer : Proc(HTTP::Server::Context, Response::Error, Nil)?
      @error_envelope.renderer
    end

    def error_renderer=(renderer : Proc(HTTP::Server::Context, Response::Error, Nil)?)
      @error_envelope.renderer = renderer
    end

    # Shortcut for `error_envelope.validation_mode`.
    def validation_error_mode : ValidationErrorMode
      @error_envelope.validation_mode
    end

    def validation_error_mode=(mode : ValidationErrorMode)
      @error_envelope.validation_mode = mode
    end

    # Authentication and authorization configuration (`c.auth`).
    getter auth : Auth::Configuration = Auth::Configuration.new

    # Request hygiene configuration (`c.hygiene`: body size limit, strict content-type, JSON-object rule, strict request ID).
    getter hygiene : HygieneConfiguration = HygieneConfiguration.new

    # Cookie-session / anonymous CSRF header guard configuration (`c.csrf_guard`).
    getter csrf_guard : CSRFGuardConfiguration = CSRFGuardConfiguration.new

    # Structured audit hook configuration (`c.audit`).
    getter audit : AuditConfiguration = AuditConfiguration.new

    @response_callbacks = [] of Proc(Instrumentation::RequestEvent, Nil)
    @audit_callbacks = [] of Proc(Instrumentation::AuditEvent, Nil)

    # Registers a per-response observability callback receiving `Instrumentation::RequestEvent`.
    def on_response(&block : Instrumentation::RequestEvent ->) : Nil
      @response_callbacks << ->(event : Instrumentation::RequestEvent) { block.call(event); nil }
    end

    # Registers a structured audit callback receiving `Instrumentation::AuditEvent`.
    def on_audit(&block : Instrumentation::AuditEvent ->) : Nil
      @audit.enabled = true
      @audit_callbacks << ->(event : Instrumentation::AuditEvent) { block.call(event); nil }
    end

    # Clears per-configuration response and audit callbacks (for specs).
    def clear_observability_hooks! : Nil
      @response_callbacks.clear
      @audit_callbacks.clear
    end

    # True when at least one response listener (per-config or global `Instrumentation`) is active.
    def response_listening? : Bool
      !@response_callbacks.empty? || Instrumentation.response?
    end

    # True when audit logging is enabled or at least one audit listener is active.
    def audit_listening? : Bool
      @audit.enabled? || !@audit_callbacks.empty? || Instrumentation.audit?
    end

    # :nodoc:
    def emit_audit(event : Instrumentation::AuditEvent) : Nil
      @audit_callbacks.each do |callback|
        callback.call(event)
      rescue ex
        Log.for("azu.audit").debug(exception: ex) { "Audit callback failed" }
      end
    end

    # :nodoc:
    def emit_audit!(event : Instrumentation::AuditEvent) : Nil
      @audit_callbacks.each(&.call(event))
    end

    # One-call convention preset for strict JSON APIs:
    # - `error_format = ErrorFormat::Envelope`
    # - `router.method_not_allowed = true`
    # - `router.method_override = false`
    # - `hygiene.strict_content_type = true`
    # - `hygiene.require_json_object = true`
    # - `hygiene.strict_request_id = true`
    def api_defaults! : self
      @error_format = ErrorFormat::Envelope
      @router.method_not_allowed = true
      @router.method_override = false
      @hygiene.strict_content_type = true
      @hygiene.require_json_object = true
      @hygiene.strict_request_id = true
      self
    end

    # The query parameter that picks the format of a `Response::Negotiable` (`?format=json`), or nil
    # to turn it off. A value that is not a format name (html, json, xml, text, txt) is ignored, so an
    # endpoint can have its own `format` field; rename the parameter if it also takes those values.
    property format_parameter : String? = "format"

    # The middleware pipeline handed to `App#start`, in execution order. Recorded
    # for introspection only (the development dashboard draws it).
    property handlers : Array(HTTP::Handler) = [] of HTTP::Handler

    getter templates : Templates do
      Templates.new(
        ENV.fetch("TEMPLATES_PATH", Path[TEMPLATES_PATH].expand.to_s).split(","),
        ENV.fetch("ERROR_TEMPLATE", Path[ERROR_TEMPLATE].expand.to_s),
        template_hot_reload?,
        template_preload_ignore,
        template_autoescape?
      )
    end

    getter upload : UploadConfiguration = UploadConfiguration.new

    # WebSocket security and keep-alive settings shared by `Azu::Channel`s
    getter websocket : WebSocketConfiguration = WebSocketConfiguration.new
    # Time limits on the connections the server accepts, and how many it takes at once (`ServerLimitsConfiguration`).
    getter limits : ServerLimitsConfiguration = ServerLimitsConfiguration.new

    # Spark live views (see `Azu::Spark`)
    getter spark : Spark::Configuration = Spark::Configuration.new

    # i18n configuration
    getter i18n : I18nConfiguration = I18nConfiguration.new

    # Asset pipeline configuration
    getter assets : AssetConfiguration = AssetConfiguration.new

    # Database integration settings (see `azu/cql`)
    getter database : DatabaseConfiguration = DatabaseConfiguration.new

    # Whether the dashboard may show bound values and unredacted database errors: `database.show_params` in development only.
    def show_database_params? : Bool
      database.show_params? && env.development?
    end

    # How often a cache that fell back to `NullStore` because Redis did not answer at boot asks Redis again.
    CACHE_RECONNECT_INTERVAL = 30.seconds

    @cache : Cache::Manager?
    @cache_reconnect_at : Time::Instant?
    @cache_lock = Mutex.new

    # The cache manager, built on first use. When Redis did not answer then, this is a manager that caches
    # nothing, and Redis is asked again every `CACHE_RECONNECT_INTERVAL` on a fiber of its own (no request waits
    # for it): the first answer puts the Redis-backed manager here.
    def cache : Cache::Manager
      manager = @cache
      return manager if manager && @cache_reconnect_at.nil?

      @cache_lock.synchronize do
        manager = @cache ||= initialize_cache_with_retry
        if (due = @cache_reconnect_at) && Clock.instant >= due
          @cache_reconnect_at = Clock.instant + CACHE_RECONNECT_INTERVAL
          spawn(name: "azu-cache-reconnect") { reconnect_cache }
        end
        manager
      end
    end

    # One attempt, without the boot's retries and waits.
    private def reconnect_cache : Nil
      manager = Cache::Manager.new(cache_config)
      unless manager.ping == "PONG"
        manager.store.as?(Cache::RedisStore).try(&.close)
        return
      end

      @cache_lock.synchronize do
        @cache = manager
        @cache_reconnect_at = nil
      end
      log.info { "Redis cache connection successful, caching again" }
    rescue ex
      manager.try(&.store.as?(Cache::RedisStore).try(&.close))
      log.warn(exception: ex) { "Redis cache is still unreachable" }
    end

    # Separate cache configuration object for advanced customization
    getter cache_config : Cache::Configuration do
      Cache::Configuration.new
    end

    # Starts what needs a running app: the upload temp directory and its cleanup task, plus whatever
    # `Instrumentation.on_prepare` hooks add (`azu/dev` starts the profiler and memory monitor).
    # `App#start` calls this; building a configuration, and so requiring azu, starts nothing.
    def prepare : Nil
      templates.prepare # App#prepare calls it first, before logging starts; this second call is a cheap no-op
      cache_config.validate!
      Instrumentation.prepare(self)
      upload.prepare
    end

    # The TLS context of the listener, from `ssl_key`, `ssl_cert`, `ssl_mode` and, when one is set, `ssl_ca` (the
    # authorities client certificates are checked against).
    def tls
      params = {"key" => ssl_key, "cert" => ssl_cert, "verify_mode" => ssl_mode}
      # an empty path is not "no file": OpenSSL would be asked to read it
      params["ca"] = ssl_ca unless ssl_ca.empty?
      OpenSSL::SSL::Context::Server.from_hash(params)
    end

    def tls?
      !ssl_cert.empty? && !ssl_key.empty?
    end

    def finalize
      Instrumentation.finalize(self)
    end

    # Initialize cache with retry logic and graceful fallback
    private def initialize_cache_with_retry : Cache::Manager
      manager = Cache::Manager.new(cache_config)

      # Test cache connectivity if Redis store is configured
      if cache_config.store == "redis"
        begin
          test_redis_connectivity_with_retry(manager)
        rescue ex
          # The fallback below replaces this manager: give back the Redis pool it took, or it stays open unused
          manager.store.as?(Cache::RedisStore).try(&.close)
          raise ex
        end
      end

      manager
    rescue ex : ArgumentError
      # A misconfigured cache (no Redis URL, unknown store) must fail the boot, not quietly turn caching off. Only
      # an unreachable Redis, or another runtime failure, falls back below.
      raise ex
    rescue ex
      log.error(exception: ex) { "Cache initialization failed, falling back to NullStore" }
      # Fall back to NullStore if initialization fails; `cache` asks an unreachable Redis again later
      @cache_reconnect_at = Clock.instant + CACHE_RECONNECT_INTERVAL if cache_config.store == "redis"
      fallback_config = Cache::Configuration.new
      fallback_config.enabled = false
      Cache::Manager.new(fallback_config)
    end

    # Test Redis connectivity with retry logic
    private def test_redis_connectivity_with_retry(manager : Cache::Manager)
      retries = cache_config.cache_connection_retries
      delay = cache_config.cache_connection_retry_delay

      retries.times do |attempt|
        begin
          if manager.ping == "PONG"
            log.info { "Redis cache connection successful" }
            return
          end
        rescue ex
          log.warn(exception: ex) { "Redis connection attempt #{attempt + 1}/#{retries} failed" }
        end

        if attempt < retries - 1
          sleep(delay.seconds)
          delay *= 2 # Exponential backoff
        end
      end

      raise "Redis connection failed after #{retries} attempts"
    end
  end

  # Settings for database instrumentation and the dev dashboard's database tab.
  #
  # The connection itself is CQL's: set the URL and pool with `Azu::CQL.configure { |c| c.db = ... }`.
  class DatabaseConfiguration
    # Deprecated fallback for `Azu::CQL.schema` when `CQL.config.db` was never set (defaults to
    # `DATABASE_URL`). Prefer `Azu::CQL.configure { |c| c.db = ENV["DATABASE_URL"] }`.
    property uri : String? = Env.fetch?("DATABASE_URL")
    # Open the connection on the first query instead of when the schema is created, so the app
    # (and tasks that only load it) boots without a database. `Azu::CQL.verify!` fails fast.
    property? lazy_connect : Bool = ENV.fetch("AZU_DB_LAZY", "true") == "true"
    # Which connection layer `Azu::CQL.schema` uses for `postgres://` and `postgresql://` URLs: "engine" (CQL's native
    # PostgreSQL `AsyncEngine` pool, the default) or "db" (crystal-db's pool, with whichever driver is registered,
    # e.g. the `pg` shard). `cockroachdb://` URLs use "db" unless this is "engine". From `AZU_CQL_DRIVER`; the
    # `driver:` argument of `Azu::CQL.schema` wins.
    property driver : String? = Env.fetch?("AZU_CQL_DRIVER")
    # Record queries/transactions into `Azu::QueryStore`. On by default in development, test and pipeline only: each
    # query costs a walk of the call stack and a normalized copy of its SQL, and only the development dashboard and
    # the exception page read the store. `AZU_DB_INSTRUMENT` sets it either way.
    property? instrument : Bool = ENV.fetch("AZU_DB_INSTRUMENT", Configuration.hot_reload_default.to_s) == "true"
    # Show the bound values of each statement in the dashboard and keep database error text as the server wrote it.
    # Off by default, and only honoured in development: values often hold personal data or secrets. Turning it on
    # also turns on `CQL::Telemetry.capture_params` (CQL leaves values out of its events otherwise).
    property? show_params : Bool = ENV.fetch("AZU_DB_SHOW_PARAMS", "false") == "true"
    # Same query shape this many times in one request raises an N+1 alert.
    property n_plus_one_threshold : Int32 = ENV.fetch("AZU_DB_N_PLUS_ONE_THRESHOLD", "3").to_i
    # Queries slower than this (ms) are flagged as slow.
    property slow_query_ms : Float64 = ENV.fetch("AZU_DB_SLOW_QUERY_MS", "50").to_f
    # Enables the rows and the SQL editor of the dashboard (still limited to Development + loopback clients).
    property? playground : Bool = ENV.fetch("AZU_DB_PLAYGROUND", "true") == "true"
  end

  # What the server does with a connection that is slow or one too many. Applied to the sockets the server accepts
  # (`App#start`; a server you bind yourself with `server.bind_tcp` has none of it).
  #
  # Over TLS the rules run on the decrypted request (`LimitedSSLSocket`), the handshake included in `header_timeout`.
  class ServerLimitsConfiguration
    # A timeout of 0 or less is no timeout (like nginx's 0): the wait is not limited. The variables are seconds;
    # a value that is not a number, or is not finite or longer than a year, is reported and the default kept.
    #
    # From the first byte of a request (or of the connection, TLS handshake included) to the end of its headers. A
    # client that sends them slowly, a byte at a time, is cut here however often it sends something.
    property header_timeout : Time::Span? = ServerLimitsConfiguration.seconds("SERVER_HEADER_TIMEOUT", 10)
    # Without data from the client while the server waits for it: the body of a request.
    property read_timeout : Time::Span? = ServerLimitsConfiguration.seconds("SERVER_READ_TIMEOUT", 30)
    # A write that the client does not take. Streaming responses write in pieces, each piece gets this long.
    property write_timeout : Time::Span? = ServerLimitsConfiguration.seconds("SERVER_WRITE_TIMEOUT", 60)
    # How long a kept-alive connection may wait for the next request.
    property keep_alive_timeout : Time::Span? = ServerLimitsConfiguration.seconds("SERVER_KEEP_ALIVE_TIMEOUT", 60)
    # The slowest a request body may arrive, in bytes per second: the time the server waits for it is paid for by its
    # bytes at this rate, with at most `read_timeout` of credit, so a body that comes in slower is cut even if every read
    # is within `read_timeout`: a body of n bytes is waited for at most `read_timeout + n / min_body_rate`. 0 or less
    # turns the rule off.
    property min_body_rate : Int32 = ServerLimitsConfiguration.integer("SERVER_MIN_BODY_RATE", 1024)
    # Connections served at once; the next one is closed (answered `503` with `Retry-After` on a plain connection).
    # 0 or less means no limit. The default is 10 000, or the process's open-file limit less a margin when that is
    # lower: a limit above it would never engage, and `accept` would fail with "too many open files" first.
    property max_connections : Int32 = ServerLimitsConfiguration.integer("SERVER_MAX_CONNECTIONS", ServerLimitsConfiguration.default_max_connections)

    LOG = ::Log.for("Azu::ServerLimits")

    def self.seconds(name : String, default : Int32) : Time::Span?
      value = ENV[name]?.try(&.strip)
      return default.seconds if value.nil? || value.empty? # empty, as a compose .env leaves it, is unset
      number = value.to_f?
      if number.nil? || !number.finite? || number.abs > 31_536_000
        LOG.warn { "#{name}=#{value.inspect} is not a number of seconds (up to a year); using #{default}" }
        return default.seconds
      end
      number > 0 ? number.seconds : nil
    end

    def self.integer(name : String, default : Int32) : Int32
      value = ENV[name]?.try(&.strip)
      return default if value.nil? || value.empty?
      value.to_i? || begin
        LOG.warn { "#{name}=#{value.inspect} is not an integer; using #{default}" }
        default
      end
    end

    # 10 000, or what the open-file limit leaves after a margin for the files, sockets and pipes the process holds.
    def self.default_max_connections : Int32
      return 10_000 unless LibC.getrlimit(LibC::RLIMIT_NOFILE, out limit) == 0
      current = limit.rlim_cur
      return 10_000 if current >= 1_000_000 # also "unlimited"
      Math.max(16, Math.min(10_000, current.to_i - 256))
    end
  end

  # Configuration for file upload handling
  class UploadConfiguration
    property max_file_size : UInt64 = ENV.fetch("UPLOAD_MAX_FILE_SIZE", "10485760").to_u64 # 10MB default
    # The whole multipart request, headers of its parts included, counted as it streams in: a larger one is answered 413
    # after at most this many bytes (and at once when `Content-Length` already says so).
    property max_request_size : UInt64 = ENV.fetch("UPLOAD_MAX_REQUEST_SIZE", "67108864").to_u64 # 64MB default
    # The most parts (fields and files) and files of one multipart request; more is answered 413.
    property max_parts : Int32 = ENV.fetch("UPLOAD_MAX_PARTS", "100").to_i
    # The most parameters (`name=value` pairs) of one query string or urlencoded body; more is answered 413. At least 1.
    getter max_params : Int32 = UploadConfiguration.at_least_one("UPLOAD_MAX_PARAMS", ENV.fetch("UPLOAD_MAX_PARAMS", "1000").to_i)

    def max_params=(value : Int32) : Int32
      @max_params = UploadConfiguration.at_least_one("upload.max_params", value)
    end

    protected def self.at_least_one(name : String, value : Int32) : Int32
      raise ArgumentError.new("#{name} must be at least 1, not #{value}") if value < 1
      value
    end

    property max_files : Int32 = ENV.fetch("UPLOAD_MAX_FILES", "20").to_i
    property temp_dir : String = ENV.fetch("UPLOAD_TEMP_DIR", Dir.tempdir)
    property buffer_size : Int32 = ENV.fetch("UPLOAD_BUFFER_SIZE", "8192").to_i                        # 8KB default
    property cleanup_interval : Time::Span = ENV.fetch("UPLOAD_CLEANUP_INTERVAL", "3600").to_i.seconds # 1 hour
    property max_temp_age : Time::Span = ENV.fetch("UPLOAD_MAX_TEMP_AGE", "86400").to_i.seconds        # 24 hours

    @cleanup_started = false
    @cleanup_lock = Mutex.new

    # Creates the temp directory and starts the cleanup task, once. `App#start` calls this, and so
    # does the first upload for apps that never call `start`; nothing happens when the configuration
    # is built, so requiring azu leaves no directory or fiber behind.
    def prepare : Nil
      Dir.mkdir_p(temp_dir) unless Dir.exists?(temp_dir)
      start_cleanup_task
    end

    private def start_cleanup_task
      @cleanup_lock.synchronize do
        return if @cleanup_started
        @cleanup_started = true
      end
      spawn(name: "upload-cleanup") do
        loop do
          sleep cleanup_interval
          cleanup_old_files
        end
      rescue ex
        Log.for("Azu::UploadConfiguration").error(exception: ex) { "Upload cleanup task failed" }
      end
    end

    private def cleanup_old_files
      return unless Dir.exists?(temp_dir)

      Dir.glob(Path[temp_dir, "azu_upload_*"].to_s).each do |file_path|
        next unless ::File.exists?(file_path)

        file_age = Time.utc - ::File.info(file_path).modification_time
        if file_age > max_temp_age
          begin
            ::File.delete(file_path)
            Log.for("Azu::UploadConfiguration").debug { "Cleaned up old upload file: #{file_path}" }
          rescue ex
            Log.for("Azu::UploadConfiguration").warn(exception: ex) { "Failed to cleanup upload file: #{file_path}" }
          end
        end
      end
    rescue ex
      Log.for("Azu::UploadConfiguration").error(exception: ex) { "Upload cleanup failed" }
    end
  end

  # Configuration for WebSocket channels
  #
  # ```
  # MyApp.configure do |c| # a module that includes Azu
  #   c.websocket.allowed_origins = ["https://app.example.com"]
  #   c.websocket.max_message_size = 64 * 1024
  #   c.websocket.ping_interval = 20.seconds
  # end
  # ```
  class WebSocketConfiguration
    # Origins accepted besides the request's own origin; "*" accepts any origin
    property allowed_origins : Array(String) = ENV.fetch("WEBSOCKET_ALLOWED_ORIGINS", "").split(',').map(&.strip).reject(&.empty?)

    # Largest accepted message in bytes; bigger messages close the connection
    property max_message_size : Int32 = ENV.fetch("WEBSOCKET_MAX_MESSAGE_SIZE", "1048576").to_i

    # Interval between server pings, nil disables them
    property ping_interval : Time::Span? = begin
      seconds = ENV.fetch("WEBSOCKET_PING_INTERVAL", "30").to_i
      seconds > 0 ? seconds.seconds : nil
    end

    # A connection from which no frame (a message, a ping, a pong) arrives for this long is closed, checked at each
    # server ping; nil disables it. By default 90 seconds (three missed pongs), or twice `ping_interval` when that
    # is longer, so a long ping interval alone never makes the boot check fail.
    property idle_timeout : Time::Span? = WebSocketConfiguration.default_idle_timeout

    # :nodoc:
    def self.default_idle_timeout : Time::Span?
      seconds = ENV.fetch("WEBSOCKET_IDLE_TIMEOUT", "90").to_i
      return if seconds <= 0
      ping = ENV.fetch("WEBSOCKET_PING_INTERVAL", "30").to_i
      ENV["WEBSOCKET_IDLE_TIMEOUT"]? ? seconds.seconds : {seconds, ping * 2}.max.seconds
    end

    # Frames one connection may have waiting to be written. A peer that lets it fill is not reading: it is closed
    # with 1013 (try again later) instead of holding the broadcasts of everyone else.
    property outbox_capacity : Int32 = ENV.fetch("WEBSOCKET_OUTBOX_CAPACITY", "256").to_i

    # How long one write to an upgraded socket may wait for the peer; nil (`WEBSOCKET_WRITE_TIMEOUT=0`) waits for ever.
    property write_timeout : Time::Span? = begin
      seconds = ENV.fetch("WEBSOCKET_WRITE_TIMEOUT", "30").to_i
      seconds > 0 ? seconds.seconds : nil
    end

    # The most topics one connection may subscribe to; `Channel#subscribe` raises `Channel::TooManySubscriptions` past it
    property max_subscriptions : Int32 = ENV.fetch("WEBSOCKET_MAX_SUBSCRIPTIONS", "64").to_i

    # Turns Nagle's algorithm off on upgraded sockets (`TCP_NODELAY`). On by default: a Spark event is
    # answered by two small writes, and with Nagle on the second waits for the peer's delayed ACK
    # (about 40 ms per round trip on a Linux peer). Set `WEBSOCKET_TCP_NODELAY=false` to keep the
    # operating system's default. Plain TCP sockets are set at the upgrade; a TLS listener started by
    # `App#start` is built on `Azu::LimitedTCPServer`, so every connection it accepts is set.
    property? tcp_nodelay : Bool = WebSocketConfiguration.flag("WEBSOCKET_TCP_NODELAY", true)

    # Reads a boolean variable: true, 1, on, yes / false, 0, off, no (any case). Anything else keeps
    # *default* and logs one warning naming the variable.
    def self.flag(name : String, default : Bool) : Bool
      value = ENV[name]?.try(&.strip.downcase)
      return default if value.nil? || value.empty?
      case value
      when "true", "1", "on", "yes"  then true
      when "false", "0", "off", "no" then false
      else
        Log.for("Azu").warn { "#{name} is not a boolean (use true or false); keeping #{default}" }
        default
      end
    end
  end

  # Configuration for internationalization (i18n)
  #
  # ```
  # MyApp.configure do |c| # a module that includes Azu
  #   c.i18n.load_path = ["locales", "config/locales"]
  #   c.i18n.default_locale = "en"
  #   c.i18n.available_locales = ["en", "es", "fr"]
  #   c.i18n.fallback_locale = "en"
  # end
  # ```
  class I18nConfiguration
    # Directories to load translation files from
    property load_path : Array(String) = ENV.fetch("I18N_LOAD_PATH", "locales").split(",")

    # Default locale for the application
    property default_locale : String = ENV.fetch("I18N_DEFAULT_LOCALE", "en")

    # The locales `Handler::Locale` may pick; empty leaves `Helpers::I18n`'s own list (`["en"]`)
    property available_locales : Array(String) = ENV.fetch("I18N_AVAILABLE_LOCALES", "").split(",").reject(&.empty?)

    # Fallback locale when translation is missing
    property fallback_locale : String? = begin
      value = ENV.fetch("I18N_FALLBACK_LOCALE", "")
      value.empty? ? nil : value
    end

    # Whether to raise on missing translations (useful for development)
    property? raise_on_missing : Bool = ENV.fetch("I18N_RAISE_ON_MISSING", "false") == "true"

    # Format for missing translation keys
    property missing_key_format : String = ENV.fetch("I18N_MISSING_KEY_FORMAT", "[missing: %{key}]")

    # Building the settings changes nothing outside this object. `App#server` calls `apply`, which hands
    # the settings that differ from the built-in defaults (set in code or through `I18N_*`) to the
    # process-wide `Helpers::I18n`. Settings left at their defaults are not passed on, so an explicit
    # `Helpers::I18n.configure` is never overwritten by defaults.
    def apply : Nil
      Helpers::I18n.load_path = load_path if load_path != DEFAULT_LOAD_PATH && load_path.any? { |path| Dir.exists?(path) }
      Helpers::I18n.default_locale = default_locale if default_locale != DEFAULT_LOCALE
      Helpers::I18n.available_locales = available_locales unless available_locales.empty?
      Helpers::I18n.fallback_locale = fallback_locale if fallback_locale
      Helpers::I18n.raise_on_missing = raise_on_missing? if raise_on_missing?
      Helpers::I18n.missing_key_format = missing_key_format if missing_key_format != DEFAULT_MISSING_KEY_FORMAT
    end

    DEFAULT_LOAD_PATH          = ["locales"]
    DEFAULT_LOCALE             = "en"
    DEFAULT_MISSING_KEY_FORMAT = "[missing: %{key}]"
  end

  # Configuration for asset pipeline
  #
  # ```
  # MyApp.configure do |c| # a module that includes Azu
  #   c.assets.prefix = "/assets"
  #   c.assets.path = "public/assets"
  #   c.assets.fingerprint = true
  #   c.assets.manifest_path = "public/assets/manifest.json"
  # end
  # ```
  class AssetConfiguration
    # URL prefix for asset paths
    property prefix : String = ENV.fetch("ASSETS_PREFIX", "/assets")

    # File system path to assets directory
    property path : String = ENV.fetch("ASSETS_PATH", "public/assets")

    # Whether to append content hash fingerprints to asset URLs
    property? fingerprint : Bool = ENV.fetch("ASSETS_FINGERPRINT", "true") == "true"

    # Path to asset manifest file (for fingerprinted assets)
    property manifest_path : String = ENV.fetch("ASSETS_MANIFEST_PATH", "public/assets/manifest.json")

    # Cache-Control header max-age for assets (in seconds)
    property cache_max_age : Int32 = ENV.fetch("ASSETS_CACHE_MAX_AGE", "31536000").to_i # 1 year

    # Whether to include integrity hashes (SRI)
    property? integrity : Bool = ENV.fetch("ASSETS_INTEGRITY", "false") == "true"

    # Loaded manifest data (cached)
    @manifest : Hash(String, String)? = nil
    @manifest_mutex : Mutex = Mutex.new
    @manifest_mtime : Time? = nil

    def initialize
    end

    # Get the fingerprinted path for an asset
    def fingerprinted_path(asset : String) : String
      return "#{prefix}/#{asset}" unless fingerprint?

      manifest_data = load_manifest
      if fingerprinted = manifest_data[asset]?
        "#{prefix}/#{fingerprinted}"
      else
        "#{prefix}/#{asset}"
      end
    end

    # Load or reload the asset manifest
    def load_manifest : Hash(String, String)
      @manifest_mutex.synchronize do
        if (cached = @manifest) && !manifest_changed?
          return cached
        end

        if File.exists?(manifest_path)
          begin
            content = File.read(manifest_path)
            @manifest = Hash(String, String).from_json(content)
            @manifest_mtime = File.info(manifest_path).modification_time
          rescue ex
            Log.for("Azu::AssetConfiguration").warn(exception: ex) { "Failed to load asset manifest" }
            @manifest = {} of String => String
          end
        else
          @manifest = {} of String => String
        end

        @manifest || {} of String => String
      end
    end

    private def manifest_changed? : Bool
      mtime = @manifest_mtime
      return true unless mtime
      return false unless File.exists?(manifest_path)

      File.info(manifest_path).modification_time > mtime
    rescue
      false
    end
  end
end
