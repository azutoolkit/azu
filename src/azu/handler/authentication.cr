require "http/server/handler"
require "../router"
require "../auth/access"
require "../auth/authenticator"
require "../instrumentation"
require "../response"
require "../request_context"
require "../log_text"

module Azu
  module Auth
    # Marker module included by `Azu::Handler::Authentication`.
    # Custom application authentication handlers may also `include Azu::Auth::AuthenticationStage`
    # so `App#validate_pipeline!` recognizes them at boot.
    module AuthenticationStage
    end

    # Post-routing authorization hook (`Router::Hook`) that runs after `404`/`405` and before
    # the endpoint action.
    #
    # Checks:
    # 1. `route.effective_requirement(auth_config)` against `context.principal?` (`403` with `code: "forbidden"`).
    # 2. The enrolment gate (`principal.enrolment_pending?` or `auth_config.enrolment_gate`) unless
    #    `route.enrolment_exempt?` or `route.public?` (`403` with `auth_config.enrolment_error_code`).
    class Authorize
      include Router::Hook

      # *outer* is the hook of the app this one is mounted on, for the defaults *config* does not set.
      def initialize(@config : Azu::Configuration? = nil, @outer : Authorize? = nil)
      end

      def call(context : HTTP::Server::Context, route : Router::Route) : Nil
        return if skip_route?(context, route)

        cfg = @config || Azu.current_config
        auth = cfg.auth

        principal = require_principal!(context, auth)
        verify_requirement!(principal, route, auth)
        verify_enrolment!(principal, route, auth)
      end

      private def skip_route?(context : HTTP::Server::Context, route : Router::Route) : Bool
        route.public? || (context.request.method == "OPTIONS" && !route.method.options?)
      end

      private def require_principal!(context : HTTP::Server::Context, auth : Configuration) : Principal
        context.principal? || raise Response::AuthenticationError.new(
          auth.unauthorized_message,
          code: auth.unauthorized_code,
          www_authenticate: auth.www_authenticate
        )
      end

      # :nodoc: The access a route without `requires:` gets, and the roles it is read with: this app's default, else that of the
      # app it is mounted on.
      def default_access(method : Azu::Method) : {Access::Requirement, Array(String)}?
        if (auth = @config.try(&.auth)) && (req = auth.default_access_for(method))
          return {req, auth.roles}
        end
        @outer.try(&.default_access(method))
      end

      # Whether agents need an invitation here, or in an app this one is mounted on.
      protected def agents_opt_in? : Bool
        !!@config.try(&.auth.agents_opt_in?) || !!@outer.try(&.agents_opt_in?)
      end

      # :nodoc: This hook for the apps mounted on *config*'s: one without a configuration would take theirs.
      def for_mounts(config : Azu::Configuration) : Authorize
        @config ? self : Authorize.new(config)
      end

      private def verify_requirement!(principal : Principal, route : Router::Route, auth : Configuration) : Nil
        req, roles = route.effective_requirement(auth), auth.roles
        if req.nil? && (inherited = @outer.try(&.default_access(route.method)))
          req, roles = inherited
        end
        verify_agent!(principal, req, auth)
        return unless req

        unless req.role_and_permissions_satisfied_by?(principal, roles)
          raise Response::AuthorizationError.new(
            auth.forbidden_message,
            code: auth.forbidden_code
          )
        end

        verify_mfa!(principal, route, req, auth) if req.mfa_requirement?
      end

      # An agent the route's rules (or `c.auth.agents = :opt_in`) keep out: 403 with the rule's own code.
      private def verify_agent!(principal : Principal, req : Access::Requirement?, auth : Configuration) : Nil
        return unless principal.agent?
        opt_in = auth.agents_opt_in? || !!@outer.try(&.agents_opt_in?)
        code = if req
                 req.agent_refusal(principal, opt_in)
               elsif opt_in
                 "agents_not_allowed"
               end
        return unless code
        raise Response::AuthorizationError.new(auth.agent_messages[code]? || auth.forbidden_message, code: code)
      end

      private def verify_mfa!(
        principal : Principal,
        route : Router::Route,
        req : Access::Requirement,
        auth : Configuration,
      ) : Nil
        mfa_ok = if gate = auth.mfa_gate
                   gate.call(principal, route) && req.mfa_satisfied_by?(principal)
                 else
                   req.mfa_satisfied_by?(principal)
                 end
        return if mfa_ok

        err = Response::AuthorizationError.new(
          auth.mfa_error_message,
          code: auth.mfa_error_code
        )
        if challenge_header = auth.mfa_www_authenticate.presence
          err.headers["WWW-Authenticate"] = challenge_header
        end
        raise err
      end

      private def verify_enrolment!(principal : Principal, route : Router::Route, auth : Configuration) : Nil
        return if route.enrolment_exempt?

        enrolment_blocked = if gate = auth.enrolment_gate
                              !gate.call(principal, route)
                            else
                              principal.enrolment_pending?
                            end
        return unless enrolment_blocked

        raise Response::AuthorizationError.new(
          auth.enrolment_error_message,
          code: auth.enrolment_error_code
        )
      end
    end

    # Post-routing around/after hook that records structured `Instrumentation::AuditEvent` records
    # for state-changing requests and routes configured with `audit_action:` or `audit_critical: true`.
    class AuditHook
      include Router::Hook

      STATE_CHANGING_METHODS = %w[POST PUT PATCH DELETE]

      # The most clients whose anonymous events are counted at once (see `AuditConfiguration#anonymous_rate_limit`).
      MAX_BUCKETS = 10_000

      private struct RateBucket
        property count : Int32
        property window_start : Time::Instant

        def initialize(@count : Int32, @window_start : Time::Instant)
        end
      end

      @buckets = Hash(String, RateBucket).new
      @buckets_mutex = Mutex.new

      def initialize(@config : Azu::Configuration? = nil)
      end

      # Pre-action hook: for `audit_critical: true` routes, writes a `:pending` audit record first
      # and refuses the request with `503 Service Unavailable` (`code: "audit_unavailable"`) if the write fails.
      def around(context : HTTP::Server::Context, route : Router::Route, &) : Nil
        if route.audit_critical?
          cfg = @config || Azu.current_config
          pending_event = build_event(
            context: context,
            route: route,
            status: 0,
            outcome: Instrumentation::AuditOutcome::Pending,
            error_code: nil,
            duration: Time::Span.zero
          )
          begin
            cfg.emit_audit!(pending_event)
            Instrumentation.report_audit!(pending_event)
          rescue
            raise Response::ServiceUnavailable.new(
              cfg.audit.critical_error_message,
              code: cfg.audit.critical_error_code
            )
          end
        end

        yield
      end

      # Post-action hook (`Router::Hook` interface): records the final outcome.
      def after(
        context : HTTP::Server::Context,
        route : Router::Route,
        error : Response::Error?,
      ) : Nil
        duration = Time.instant - context.azu_started_at
        after(context, route, duration, error)
      end

      # Post-action hook with explicit duration: records the final outcome (`Succeeded`, `Denied`, `RateLimited`, `Failed`).
      def after(
        context : HTTP::Server::Context,
        route : Router::Route,
        duration : Time::Span,
        error : Response::Error?,
      ) : Nil
        cfg = @config || Azu.current_config
        return unless cfg.audit_listening?
        return unless auditable_route?(context, route)

        status = error.try(&.status.code) || context.response.status_code
        error_code = error.try(&.code)
        outcome = outcome_for(status)

        emit_with_rate_limit(
          cfg,
          build_event(
            context: context,
            route: route,
            status: status,
            outcome: outcome,
            error_code: error_code,
            duration: duration
          )
        )
      end

      # Emits an audit event for requests on state-changing methods that did not reach a leaf route
      # (such as pre-routing `401` or authenticated `404`/`405`).
      def emit_unmatched(
        context : HTTP::Server::Context,
        duration : Time::Span,
        error : Response::Error? = nil,
      ) : Nil
        cfg = @config || Azu.current_config
        return unless cfg.audit_listening?
        return unless STATE_CHANGING_METHODS.includes?(context.request.method.upcase)

        status = error.try(&.status.code) || context.response.status_code
        return if context.principal.nil? && status != 401 && status != 403

        error_code = error.try(&.code) || default_error_code_for(status)
        outcome = outcome_for(status)

        emit_with_rate_limit(
          cfg,
          Instrumentation::AuditEvent.new(
            action: nil,
            method: context.request.method.upcase,
            route_pattern: nil,
            path: context.request.path,
            principal: context.principal,
            status: status,
            outcome: outcome,
            error_code: error_code,
            duration: duration,
            request_id: RequestContext.current_id(context),
            client_address: client_ip(context)
          )
        )
      end

      # :nodoc:
      #
      # How many clients have an anonymous rate-limit window open.
      def tracked_clients : Int32
        @buckets_mutex.synchronize { @buckets.size }
      end

      # Resets anonymous rate-limit buckets (for specs).
      def reset_rate_limits! : Nil
        @buckets_mutex.synchronize { @buckets.clear }
      end

      private def auditable_route?(context : HTTP::Server::Context, route : Router::Route) : Bool
        return false if route.audit == false
        return true if route.audit == true
        STATE_CHANGING_METHODS.includes?(context.request.method.upcase) ||
          !route.audit_action.nil? ||
          route.audit_critical?
      end

      private def outcome_for(status : Int32) : Instrumentation::AuditOutcome
        case status
        when 401, 403
          Instrumentation::AuditOutcome::Denied
        when 429
          Instrumentation::AuditOutcome::RateLimited
        when 200..399
          Instrumentation::AuditOutcome::Succeeded
        else
          Instrumentation::AuditOutcome::Failed
        end
      end

      private def default_error_code_for(status : Int32) : String?
        case status
        when 401 then "unauthorized"
        when 403 then "forbidden"
        when 404 then "not_found"
        when 405 then "method_not_allowed"
        when 429 then "rate_limited"
        end
      end

      private def build_event(
        context : HTTP::Server::Context,
        route : Router::Route,
        status : Int32,
        outcome : Instrumentation::AuditOutcome,
        error_code : String?,
        duration : Time::Span,
      ) : Instrumentation::AuditEvent
        pattern = context.route_pattern || route.path
        action = route.audit_action || "#{context.request.method.upcase} #{pattern}"
        Instrumentation::AuditEvent.new(
          action: action,
          method: context.request.method.upcase,
          route_pattern: pattern,
          path: context.request.path,
          principal: context.principal,
          status: status,
          outcome: outcome,
          error_code: error_code,
          duration: duration,
          request_id: RequestContext.current_id(context),
          client_address: client_ip(context)
        )
      end

      private def emit_with_rate_limit(cfg : Azu::Configuration, event : Instrumentation::AuditEvent) : Nil
        if event.principal.nil? && (limit = cfg.audit.anonymous_rate_limit)
          key = event.client_address || "unknown"
          window = cfg.audit.anonymous_rate_window
          now = Time.instant
          count = @buckets_mutex.synchronize { count_anonymous(key, now, window) }

          if count == limit + 1
            rate_limited_event = Instrumentation::AuditEvent.new(
              action: "audit.rate_limited",
              method: event.method,
              route_pattern: event.route_pattern,
              path: event.path,
              principal: nil,
              status: event.status,
              outcome: Instrumentation::AuditOutcome::RateLimited,
              error_code: "audit.rate_limited",
              duration: event.duration,
              request_id: event.request_id,
              client_address: event.client_address
            )
            cfg.emit_audit(rate_limited_event)
            Instrumentation.report_audit(rate_limited_event)
            return
          elsif count > limit + 1
            return
          end
        end

        cfg.emit_audit(event)
        Instrumentation.report_audit(event)
      end

      # Counts one anonymous event of *key* in its window. A window that ended starts over at the back of the table, so
      # the table stays in the order the windows began: the ended ones are at the front and are dropped here, and past
      # MAX_BUCKETS the oldest window goes. Call inside `@buckets_mutex`.
      private def count_anonymous(key : String, now : Time::Instant, window : Time::Span) : Int32
        while (first = @buckets.first_value?) && (now - first.window_start) >= window
          @buckets.shift
        end

        if bucket = @buckets[key]?
          @buckets[key] = RateBucket.new(bucket.count + 1, bucket.window_start)
          return bucket.count + 1
        end

        @buckets.shift if @buckets.size >= MAX_BUCKETS
        @buckets[key] = RateBucket.new(1, now)
        1
      end

      # The client the event is recorded for and anonymous events are counted under: the connection's peer, or the
      # client `X-Forwarded-For` names when the peer is one of `config.trusted_proxies` (see `ClientAddress.client`).
      # The header alone is never believed (the sender writes it), and the port is left out (it changes per connection).
      private def client_ip(context : HTTP::Server::Context) : String?
        Handler::ClientAddress.of(context.request, (@config || Azu.current_config).trusted_proxy_networks)
      end
    end
  end

  module Handler
    # Pre-routing authentication middleware (`401` before `404`/`405`).
    #
    # - Checks `router.public_route?(context)` first (which memoizes the route lookup on `context`
    #   so `Router#process` never matches twice). If the exact `(verb, path)` is `public: true`
    #   (or an `OPTIONS` preflight on a path with a public route, or `HEAD` on a public `GET`),
    #   authentication is skipped and headers are ignored.
    # - Otherwise runs the configured `Auth::Authenticator` and `principal.valid?(context)`,
    #   attaching `context.principal` or answering `401 Unauthorized` before routing reveals
    #   whether the target path or method exists.
    class Authentication
      include HTTP::Handler
      include Auth::AuthenticationStage

      private LOG = ::Log.for("Azu::Handler::Authentication")

      getter authenticator : Auth::Authenticator?

      def initialize(@authenticator : Auth::Authenticator? = nil, @config : Configuration? = nil)
      end

      def self.new(config : Configuration) : self
        new(nil, config)
      end

      def self.new(&block : HTTP::Server::Context -> Auth::Principal?) : self
        new(Auth::ProcAuthenticator.new(block))
      end

      def call(context : HTTP::Server::Context)
        cfg = @config || Azu.current_config
        if cfg.router.public_route?(context)
          call_next(context)
          return
        end

        auth_cfg = cfg.auth
        auth = @authenticator || auth_cfg.authenticator

        begin
          # A principal an earlier stage set (`Handler::AgentGate`) is kept: that stage checked the credentials.
          # Without one, and without an authenticator, nobody gets in.
          principal = context.principal? || auth.try(&.authenticate(context))
          unless principal
            raise Response::AuthenticationError.new(
              auth_cfg.unauthorized_message,
              code: auth_cfg.unauthorized_code,
              www_authenticate: auth_cfg.www_authenticate
            )
          end

          unless principal.valid?(context)
            raise Response::AuthenticationError.new(
              "Credentials are no longer valid",
              code: auth_cfg.unauthorized_code,
              www_authenticate: auth_cfg.www_authenticate
            )
          end

          context.principal = principal
        rescue Auth::VerificationUnavailable
          render_auth_error(context, cfg, unavailable_error)
          return
        rescue ex : Response::AuthenticationError
          render_auth_error(context, cfg, ex)
          return
        end

        call_next(context)
      end

      private def unavailable_error : Response::ServiceUnavailable
        err = Response::ServiceUnavailable.new(
          "Authentication service temporarily unavailable",
          retry_after: 1,
          code: "temporarily_unavailable"
        )
        err.headers["Cache-Control"] = "no-store"
        err
      end

      private def render_auth_error(context : HTTP::Server::Context, cfg : Configuration, ex : Response::Error) : Nil
        context.azu_last_error = ex
        LogText.log_client_error(LOG, ex.status_code) do
          LogText.client_error_line(context.request.method, context.request.path, ex.status_code, ex.title)
        end
        ex.to_s(context)
        cfg.report_unmatched_and_response_for(context) unless context.azu_in_app_scope?
      end
    end
  end

  class Configuration
    # :nodoc:
    def report_response_for(context : HTTP::Server::Context) : Nil
      return unless response_listening?

      duration = Time.instant - context.azu_started_at
      pattern = context.matched_route ? context.route_pattern : nil
      event = Instrumentation::RequestEvent.new(
        method: context.request.method,
        route_pattern: pattern,
        path: context.request.path,
        status: context.response.status_code,
        duration: duration,
        request_id: RequestContext.current_id(context)
      )
      @response_callbacks.each do |callback|
        callback.call(event)
      rescue ex
        Log.for("azu.instrumentation").debug(exception: ex) { "on_response callback failed" }
      end
      Instrumentation.report_response(event)
    end

    # :nodoc:
    def report_unmatched_and_response_for(context : HTTP::Server::Context) : Nil
      unless context.matched_route || context.azu_unmatched_audited?
        context.azu_unmatched_audited = true
        duration = Time.instant - context.azu_started_at
        hook_emitted = false
        @router.after_hooks.each do |hook|
          if hook.is_a?(Auth::AuditHook)
            hook.emit_unmatched(context, duration, context.azu_last_error)
            hook_emitted = true
          end
        end
        if !hook_emitted && audit_listening?
          Auth::AuditHook.new(self).emit_unmatched(context, duration, context.azu_last_error)
        end
      end
      report_response_for(context)
    end

    # Idempotently installs the post-routing hooks (`Auth::Authorize`, `Handler::CSRF` header guard,
    # `Hygiene::BodyCheck`, and `Auth::AuditHook`) on `router` in the contract check order, and those of every mounted
    # app on its own router: a request for a mount never meets the hooks of the router it is mounted on.
    def install_preset_hooks! : Nil
      PRESET_LOCK.synchronize { install_presets(Set(Configuration).new.compare_by_identity) }
    end

    # One at a time: a worker's fibers may be the first to need the hooks (`MCP::Invocation`).
    private PRESET_LOCK = Mutex.new

    # *inherited* is the access hook of the app this one is mounted on: it decides for a mounted app without
    # authentication of its own, and gives one that has it the defaults it does not set.
    protected def install_presets(seen : Set(Configuration), inherited : Auth::Authorize? = nil) : Nil
      return unless seen.add?(self) # a mount cycle ends here
      router.mount_authly if @auth.oauth_provider?
      authorize = install_authorize_preset!(inherited)
      install_csrf_preset!
      install_hygiene_preset!
      install_audit_preset!
      for_mounts = authorize.try(&.for_mounts(self))
      router.each_mounted(&.install_presets(seen, for_mounts))
    end

    # The hook that decides about access on this router, if one does.
    private def install_authorize_preset!(inherited : Auth::Authorize?) : Auth::Authorize?
      @router.before_hooks.each { |hook| return hook if hook.is_a?(Auth::Authorize) }
      hook = @auth.enabled? ? Auth::Authorize.new(self, inherited) : inherited
      @router.before_dispatch(hook) if hook
      hook
    end

    private def install_csrf_preset! : Nil
      return if !@csrf_guard.enabled? || @router.has_before_hook?(Handler::CSRF)
      @router.before_dispatch(Handler::CSRF.header_guard(@csrf_guard))
    end

    private def install_hygiene_preset! : Nil
      needs_hygiene = @auth.enabled? || !@hygiene.max_body_size.nil? || @hygiene.strict_content_type?
      return if !needs_hygiene || @router.has_before_hook?(Hygiene::BodyCheck)
      @router.before_dispatch(Hygiene::BodyCheck.new(self))
    end

    private def install_audit_preset! : Nil
      return if (!@auth.enabled? && !@audit.enabled?) || @router.has_after_hook?(Auth::AuditHook)
      audit_hook = Auth::AuditHook.new(self)
      @router.around_dispatch(audit_hook)
      @router.after_dispatch(audit_hook)
    end

    # Validates the authentication and authorization configuration at boot.
    # Raises `Configuration::BootError` on incomplete or inconsistent setup.
    #
    # The routes of a mounted app are checked with the `auth` that decides about them when a request arrives: that app's
    # own, else the one of the app it is mounted on. The *handlers* are always this app's: a mounted one's do not run.
    def check_auth_boot!(handlers : Array(HTTP::Handler)? = nil) : Nil
      check_auth(handlers, handlers || @handlers, Set(Configuration).new.compare_by_identity)
    end

    # *outer* is the app that decides for the one this is mounted on.
    protected def check_auth(handlers : Array(HTTP::Handler)?, pipeline : Array(HTTP::Handler), seen : Set(Configuration), outer : Configuration? = nil) : Nil
      return unless seen.add?(self) # a mount cycle ends here
      install_preset_hooks! if @auth.enabled?
      decides = outer && !@auth.enabled? ? outer : self
      decides.check_routes!(router, handlers, pipeline)
      router.each_mounted(&.check_auth(handlers, pipeline, seen, decides))
    end

    protected def check_routes!(router : Router, handlers : Array(HTTP::Handler)?, pipeline : Array(HTTP::Handler)) : Nil
      entries = router.route_table(include_mounts: false)
      authorize = router.before_hooks.each.compact_map(&.as?(Auth::Authorize)).first?
      validate_known_roles!(entries)
      validate_auth_pipeline!(entries, authorize, handlers, pipeline)
      validate_route_coverage!(entries, authorize) if authorize
    end

    private def validate_known_roles!(entries : Array(Router::RouteEntry)) : Nil
      return if @auth.roles.empty?

      if default_req = @auth.default_access
        ensure_roles_known!(default_req.roles, "in c.auth.default_access")
      end
      @auth.verb_defaults.each do |method, req|
        ensure_roles_known!(req.roles, "in c.auth default for #{method.to_s.upcase}")
      end
      entries.each do |entry|
        if req = entry.requires
          ensure_roles_known!(req.roles, "on route #{entry.method.to_s.upcase} #{entry.pattern}")
        end
      end
    end

    private def ensure_roles_known!(roles : Array(String), location : String) : Nil
      roles.each do |role|
        if @auth.role_index(role).nil?
          raise BootError.new("Unknown role #{role.inspect} #{location}; known roles in c.auth.roles are #{@auth.roles.inspect}")
        end
      end
    end

    private def validate_auth_pipeline!(entries : Array(Router::RouteEntry), authorize : Auth::Authorize?, handlers : Array(HTTP::Handler)?, pipeline : Array(HTTP::Handler)) : Nil
      has_route_requires = requires_configured?(entries)

      if (has_route_requires || @auth.enabled?) && !authorize
        raise BootError.new("Routes declare `requires:` (or auth defaults are configured), but `Azu::Auth::Authorize` is not registered on the router")
      end

      return unless authorize || has_route_requires || @auth.enabled?
      ensure_authentication_stage!(handlers, pipeline)
    end

    private def requires_configured?(entries : Array(Router::RouteEntry)) : Bool
      entries.any? { |entry| !entry.requires.nil? } || !@auth.default_access.nil? || !@auth.verb_defaults.empty?
    end

    private def ensure_authentication_stage!(handlers : Array(HTTP::Handler)?, pipeline : Array(HTTP::Handler)) : Nil
      has_stage_handler = pipeline.any? { |handler| handler.is_a?(Auth::AuthenticationStage) || handler.class.name == "Authly::Handler::Bearer" }
      if @auth.authenticator.nil? && !has_stage_handler
        raise BootError.new("Authorization is configured, but no `c.auth.authenticator` or `Azu::Auth::AuthenticationStage` handler is present")
      end
      if handlers && !has_stage_handler
        raise BootError.new("Authorization is configured, but no `Azu::Handler::Authentication` (or `Azu::Auth::AuthenticationStage`) handler is in the middleware pipeline")
      end
    end

    private def validate_route_coverage!(entries : Array(Router::RouteEntry), authorize : Auth::Authorize) : Nil
      entries.each do |entry|
        next if entry.public?
        effective = entry.requires || @auth.default_access_for(entry.method) || authorize.default_access(entry.method)
        if effective.nil?
          raise BootError.new("Route #{entry.method.to_s.upcase} #{entry.pattern} is not marked `public: true` and has no `requires:` or default role configured")
        end
      end
    end
  end
end
