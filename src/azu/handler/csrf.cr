require "random/secure"
require "crypto/subtle"
require "openssl/hmac"
require "http"
require "html"
require "base64"

module Azu
  # Configuration for the cookie-session / anonymous CSRF header guard (`c.csrf_guard`).
  class CSRFGuardConfiguration
    # Whether the CSRF header guard is enabled.
    property? enabled : Bool = false

    # Required header name on state-changing requests (`POST`, `PUT`, `PATCH`, `DELETE`).
    property header_name : String = "X-Requested-With"

    # Optional expected header value. When `nil`, any non-empty header value satisfies the guard.
    property expected_value : String? = nil

    # When `true`, also compares the header value against `session_adapter.csrf_token(context)` in constant time.
    property? verify_session_token : Bool = false

    # Whether to also run `Handler::CSRF#validate_origin` when `Origin` or `Referer` is present.
    property? check_origin : Bool = false

    # Stable error code returned on 403 refusal.
    property error_code : String = "csrf"

    # Human-readable error message returned on 403 refusal.
    property error_message : String = "CSRF header check failed"
  end

  module Handler
    # The CSRF Handler implements Cross-Site Request Forgery protection
    # following OWASP recommendations for token-based mitigation.
    # Can be used either in the HTTP::Handler pipeline or as a post-routing `Router::Hook`.
    class CSRF
      include HTTP::Handler
      include Router::Hook

      # HTTP methods that require CSRF protection
      UNSAFE_METHODS = %w[POST PUT PATCH DELETE]

      # Headers and parameters for CSRF tokens
      HEADER_KEY = "X-CSRF-TOKEN"
      PARAM_KEY  = "_csrf"
      COOKIE_KEY = "csrf_token"

      # Token configuration
      TOKEN_LENGTH       = 32
      HMAC_SECRET_LENGTH = 64

      # Cookie configuration
      COOKIE_MAX_AGE   = 86400 # 24 hours
      COOKIE_SAME_SITE = HTTP::Cookie::SameSite::Strict

      # CSRF protection strategy
      enum Strategy
        # Synchronizer Token Pattern - token stored in session/cookie, verified against form/header
        SynchronizerToken
        # Double Submit Cookie Pattern with HMAC signing (recommended)
        SignedDoubleSubmit
        # Simple Double Submit Cookie (not recommended, but available)
        DoubleSubmit
      end

      # Where the SynchronizerToken strategy keeps the token it compares a request against.
      abstract class TokenStore
        abstract def read(context : HTTP::Server::Context) : String?
        abstract def write(context : HTTP::Server::Context, token : String) : Nil
      end

      # The default: a cookie of the handler (`cookie_name`, `cookie_max_age`, ...). The client holds
      # the token, so this is not a synchronizer in the strict sense; prefer `SessionTokenStore`.
      class CookieTokenStore < TokenStore
        def initialize(@handler : CSRF)
        end

        def read(context : HTTP::Server::Context) : String?
          @handler.cookie_token(context)
        end

        def write(context : HTTP::Server::Context, token : String) : Nil
          @handler.set_token_cookie(context, token)
        end
      end

      # Keeps the token in the session, through `Azu.session_adapter` (`csrf_token` and
      # `store_csrf_token`). `Session::SessionHandler` must come before `CSRF` in the handler chain.
      #
      # A read that fails (no adapter, no session for this request) logs and answers no token, so a
      # state-changing request is refused with 403 instead of crashing; issuing a token still raises
      # (`SessionAdapter::NotConfigured` without an adapter), so a misconfiguration is not silent.
      class SessionTokenStore < TokenStore
        def read(context : HTTP::Server::Context) : String?
          adapter.csrf_token(context).presence
        rescue ex
          Log.for("Azu::Handler::CSRF").warn { "session CSRF token unavailable: #{ex.message}" }
          nil
        end

        def write(context : HTTP::Server::Context, token : String) : Nil
          adapter.store_csrf_token(context, token)
        end

        private def adapter : SessionAdapter
          Azu.session_adapter.try { |adapter| adapter if adapter.csrf? } || raise SessionAdapter::NotConfigured.new
        end
      end

      # How much of a multipart body is looked at for the token field: the token must be a field that comes before
      # the first file part and ends within these bytes. The rest of the body is not read here.
      MULTIPART_SCAN_LIMIT = 64 * 1024

      # ... and the token field must be among the first parts: a walk over more is given up, whatever their size.
      MULTIPART_MAX_PARTS = 64

      # Bytes the multipart walks may cover in all before they follow the buffer's growth instead of every read.
      WALK_BUDGET = 262_144

      # The largest urlencoded body read for the token by default (`max_form_size`).
      FORM_SIZE_LIMIT = 1_048_576_u64

      # The body is over `max_form_size` or `upload.max_file_size`, or has too many pairs (`upload.max_params`): answered
      # with 413, never buffered past the limit.
      private class BodyTooLarge < Exception
      end

      # Hands out the bytes the handler already read, then the rest of the request body, so the endpoint reads the
      # whole body as it was sent. It peeks and skips like the body it replays, so the multipart parser
      # (`IO::Delimited`) scans ahead instead of reading a byte at a time.
      class ReplayedBody < IO
        def initialize(prefix : Bytes, @rest : IO)
          @prefix = IO::Memory.new(prefix)
        end

        def read(slice : Bytes) : Int32
          return 0 if slice.empty?
          count = @prefix.read(slice)
          count > 0 ? count : @rest.read(slice)
        end

        # The prefix bytes left, else what the rest has buffered (nil when it cannot tell).
        def peek : Bytes?
          left = prefix_left
          left.empty? ? @rest.peek : left
        end

        def skip(bytes_count : Int) : Nil
          from_prefix = Math.min(bytes_count, prefix_left.size)
          @prefix.skip(from_prefix)
          @rest.skip(bytes_count - from_prefix) if bytes_count > from_prefix
        end

        private def prefix_left : Bytes
          @prefix.to_slice[@prefix.pos..]
        end

        def write(slice : Bytes) : NoReturn
          raise IO::Error.new("A replayed request body is read only")
        end

        def close : Nil
          @rest.close
          super
        end
      end

      # The most of a urlencoded body that is read to look for the token; a larger one is answered 413. The endpoint's
      # own limit (`upload.max_file_size`) still applies when it is smaller.
      #
      # The default is `CSRF_MAX_FORM_SIZE` (bytes) when set, else 1 MB; set it per handler with
      # `Azu::Handler::CSRF.default.max_form_size = 5_000_000_u64` or the `max_form_size:` argument.
      property max_form_size : UInt64

      # Instance-level configuration properties
      property strategy : Strategy
      @secret_key : String?
      property cookie_name : String
      property header_name : String
      property param_name : String
      property cookie_max_age : Int32
      property cookie_same_site : HTTP::Cookie::SameSite
      property? secure_cookies : Bool
      property? header_guard : Bool
      property expected_header_value : String?
      property? verify_session_token : Bool
      property error_code : String
      property error_message : String
      # Used by the SynchronizerToken strategy; the cookie-based strategies always use their cookie.
      setter token_store : TokenStore?

      def token_store : TokenStore
        @token_store ||= CookieTokenStore.new(self)
      end

      # Default instance for backward compatibility
      @@default_instance : CSRF? = nil
      @@instance_mutex = Mutex.new
      @@shared_secret_key : String? = nil
      @@exempt_paths = Set(String).new
      @@exempt_rules = [] of Proc(String, Bool)

      # Exempts one exact path from the check, for an endpoint that protects itself another way
      # (the dev dashboard's SQL editor does: development only, loopback clients only, same
      # origin and a custom header). Order independent: it applies to every CSRF handler, wherever
      # it sits in the pipeline relative to the registering handler.
      def self.exempt(path : String) : Nil
        @@instance_mutex.synchronize { @@exempt_paths << path }
      end

      # The same for paths that are not known yet, those of an app before it is mounted: *rule* is asked with the path of
      # each request that changes something. It must name exact paths too.
      def self.exempt(&rule : String -> Bool) : Nil
        @@instance_mutex.synchronize { @@exempt_rules += [rule] }
      end

      def self.exempt?(path : String) : Bool
        paths, rules = @@instance_mutex.synchronize { {@@exempt_paths.includes?(path), @@exempt_rules} }
        paths || rules.any?(&.call(path))
      end

      # Exception for CSRF validation failures
      class InvalidTokenError < Exception
        def initialize(message = "Invalid CSRF token")
          super(message)
        end
      end

      def initialize(
        @skip_routes : Array(String) = [] of String,
        @strategy : Strategy = Strategy::SignedDoubleSubmit,
        secret_key : String? = nil,
        @cookie_name : String = COOKIE_KEY,
        @header_name : String = HEADER_KEY,
        @param_name : String = PARAM_KEY,
        @cookie_max_age : Int32 = COOKIE_MAX_AGE,
        @cookie_same_site : HTTP::Cookie::SameSite = COOKIE_SAME_SITE,
        @secure_cookies : Bool = true,
        @token_store : TokenStore? = nil,
        defer_secret : Bool = false,
        max_form_size : UInt64? = nil,
        @check_origin : Bool = true,
        @header_guard : Bool = false,
        @expected_header_value : String? = nil,
        @verify_session_token : Bool = false,
        @error_code : String = "csrf",
        @error_message : String = "CSRF header check failed",
        @log : Log = Log.for("Azu::Handler::CSRF"),
      )
        @max_form_size = max_form_size || ENV["CSRF_MAX_FORM_SIZE"]?.try(&.to_u64?) || FORM_SIZE_LIMIT
        key = secret_key
        key = @@shared_secret_key if key.nil? && @@shared_secret_key && !@@shared_secret_key.try(&.empty?)
        @secret_key = key.presence.try { |given| checked_secret(given) }
        unless @header_guard
          self.secret_key unless defer_secret
          @@in_use.set(true)
        end
      end

      # Builds a header-guard CSRF instance from `CSRFGuardConfiguration`.
      def self.header_guard(config : CSRFGuardConfiguration = Azu.current_config.csrf_guard) : CSRF
        new(
          header_guard: true,
          header_name: config.header_name,
          expected_header_value: config.expected_value,
          verify_session_token: config.verify_session_token?,
          check_origin: config.check_origin?,
          error_code: config.error_code,
          error_message: config.error_message,
          defer_secret: true
        )
      end

      # Whether a state-changing request that names its origin (an `Origin` header, else a `Referer`) must come
      # from the origin this app is served under (`validate_origin`), as well as carry a token. Browsers send
      # `Origin` with every cross-site `POST`, so a forged request is refused even when its token is somehow valid
      # (a cookie planted from a sibling subdomain, say). A request that names no origin, from an API client or
      # `curl`, is checked by its token alone, and so is one whose origin `Azu::Handler::CORS` listed and allowed
      # earlier in the chain (`HTTP::Request#cors_allowed?`). Off with `check_origin: false`.
      property? check_origin : Bool

      @@in_use = Atomic(Bool).new(false)

      # True once a CSRF handler has been built in this process (`new`, `default` or `configure`). Templates get
      # `csrf_token`, `csrf_tag` and `csrf_metatag` only then, so the pages of an app without CSRF protection set
      # no token cookie and need no `CSRF_SECRET`.
      def self.in_use? : Bool
        @@in_use.get
      end

      # The shortest secret that is not warned about: 32 bytes, the size of the HMAC-SHA256 key.
      MIN_SECRET_BYTES = 32

      # The key tokens are signed with: the one given, else `CSRF_SECRET`. A key only this process knows breaks
      # every token after a restart and across instances, so without either it is a random per-process key (with
      # one warning) outside the strict environments, and `Azu::Env::MissingError` in one (`Azu.strict_environment?`,
      # see `Azu::Env.secret`).
      def secret_key : String
        @secret_key ||= checked_secret(Azu::Env.secret("CSRF_SECRET", production: Azu.strict_environment?))
      end

      def secret_key=(value : String) : String
        @secret_key = checked_secret(value)
      end

      # `key`, after a warning when it is shorter than the HMAC key it becomes (a random fallback never is). One
      # warning per handler whose key it becomes, when the handler is built or the key set.
      private def checked_secret(key : String) : String
        @log.warn { "the CSRF secret is #{key.bytesize} bytes long: use at least #{MIN_SECRET_BYTES} bytes (openssl rand -hex 32)" } if key.bytesize < MIN_SECRET_BYTES
        key
      end

      # Get default instance (backward compatibility)
      # Uses double-checked locking to avoid mutex contention
      def self.default(defer_secret : Bool = false) : CSRF
        instance = @@default_instance
        return instance if instance

        @@instance_mutex.synchronize do
          @@default_instance ||= new(defer_secret: defer_secret)
        end
      end

      # Forgets the default instance, the shared secret and that a handler was built (for specs).
      def self.reset_default!
        @@instance_mutex.synchronize do
          @@default_instance = nil
          @@shared_secret_key = nil
          @@in_use.set(false)
        end
      end

      # Class-level methods for backward compatibility
      # These delegate to the default instance
      def self.token(context : HTTP::Server::Context) : String
        default.token(context)
      end

      def self.tag(context : HTTP::Server::Context) : String
        default.tag(context)
      end

      def self.metatag(context : HTTP::Server::Context) : String
        default.metatag(context)
      end

      def self.validate_origin(context : HTTP::Server::Context) : Bool
        default.validate_origin(context)
      end

      # Configuration helper methods
      def self.use_signed_double_submit!
        default.strategy = Strategy::SignedDoubleSubmit
      end

      def self.use_synchronizer_token!
        default.strategy = Strategy::SynchronizerToken
      end

      def self.use_double_submit!
        default.strategy = Strategy::DoubleSubmit
      end

      # Configuration block
      def self.configure(&)
        instance = default(defer_secret: true)
        result = yield instance
        instance.secret_key # the block may have set it; if not, a production app fails here, at boot
        result
      end

      # Class-level property accessors that delegate to default instance
      def self.strategy
        default.strategy
      end

      def self.strategy=(value : Strategy)
        default.strategy = value
      end

      def self.secret_key : String
        default.secret_key
      end

      def self.secret_key=(value : String)
        @@shared_secret_key = value
        default.secret_key = value
      end

      def self.cookie_name
        default.cookie_name
      end

      def self.cookie_name=(value : String)
        default.cookie_name = value
      end

      def self.header_name
        default.header_name
      end

      def self.header_name=(value : String)
        default.header_name = value
      end

      def self.param_name
        default.param_name
      end

      def self.param_name=(value : String)
        default.param_name = value
      end

      def self.cookie_max_age
        default.cookie_max_age
      end

      def self.cookie_max_age=(value : Int32)
        default.cookie_max_age = value
      end

      def self.secure_cookies
        default.secure_cookies
      end

      def self.secure_cookies=(value : Bool)
        default.secure_cookies = value
      end

      def call(context : HTTP::Server::Context)
        # Skip CSRF protection for safe methods
        if safe_method?(context.request.method)
          call_next(context)
          return
        end

        # Skip CSRF protection for configured routes or non-cookie auth schemes (bearer / jwt)
        if skip_route?(context.request.path) || non_cookie_principal?(context)
          call_next(context)
          return
        end

        # A request that names an origin must come from this app's own, or from one a CORS handler earlier in the
        # chain allowed (no body is read for one that does not)
        if origin_refused?(context)
          refuse(context, Response::AuthorizationError.new("CSRF origin check failed", code: @error_code))
          return
        end

        # Validate CSRF token (AJAX clients send it in the header)
        if valid_token?(context)
          call_next(context)
        else
          refuse(context, Response::AuthorizationError.new(token_failure_message, code: @error_code))
        end
      rescue BodyTooLarge
        context.response.headers["Connection"] = "close" # the rest of the body is not read: do not wait for the next request in it
        refuse(context, Response::PayloadTooLarge.new)
      end

      # Post-routing `Router::Hook` entrypoint: runs after 404/405 and 403 `Auth::Authorize`.
      def call(context : HTTP::Server::Context, route : Router::Route) : Nil
        return if safe_method?(context.request.method) || route.csrf_exempt? || skip_route?(context.request.path) || non_cookie_principal?(context)

        if origin_refused?(context)
          raise Response::AuthorizationError.new("CSRF origin check failed", code: @error_code)
        end

        unless valid_token?(context)
          raise Response::AuthorizationError.new(token_failure_message, code: @error_code)
        end
      rescue BodyTooLarge
        context.response.headers["Connection"] = "close"
        raise Response::PayloadTooLarge.new
      end

      private def origin_refused?(context : HTTP::Server::Context) : Bool
        @check_origin && names_origin?(context) && !context.request.cors_allowed? && !validate_origin(context)
      end

      private def token_failure_message : String
        @header_guard ? @error_message : "CSRF token validation failed"
      end

      private def non_cookie_principal?(context : HTTP::Server::Context) : Bool
        if principal = context.principal
          principal.auth_scheme != :cookie
        else
          false
        end
      end

      # The refusal is written here, never raised to the `Rescuer`: this is where it is logged (the request headers are
      # not: they carry the cookies and credentials).
      private def refuse(context : HTTP::Server::Context, error : Response::Error) : Nil
        LogText.log_refusal(Log.for("Azu::Handler::CSRF"), context.request, error, client: true)
        error.to_s(context)
      end

      # Check if HTTP method is safe (doesn't require CSRF protection)
      private def safe_method?(method : String) : Bool
        !UNSAFE_METHODS.includes?(method.upcase)
      end

      # Check if route should skip CSRF protection: the path is a skipped route or below one. `/api` skips `/api` and
      # `/api/users`, not `/apiary`; an entry that ends in `/` skips what is below it.
      private def skip_route?(path : String) : Bool
        CSRF.exempt?(path) || @skip_routes.any? { |route| CSRF.below?(path, route) }
      end

      # :nodoc:
      def self.below?(path : String, route : String) : Bool
        return false unless path.starts_with?(route)
        route.ends_with?('/') || path.bytesize == route.bytesize || path.byte_at(route.bytesize) == '/'.ord
      end

      # Validate CSRF token based on configured strategy
      def valid_token?(context : HTTP::Server::Context) : Bool
        return validate_header_guard(context) if @header_guard

        case @strategy
        when .synchronizer_token?
          validate_synchronizer_token(context)
        when .signed_double_submit?
          validate_signed_double_submit(context)
        when .double_submit?
          validate_double_submit(context)
        else
          false
        end
      end

      private def validate_header_guard(context : HTTP::Server::Context) : Bool
        supplied = context.request.headers[@header_name]?.try(&.strip)
        return false if supplied.nil? || supplied.empty?

        if expected = @expected_header_value
          return false unless Crypto::Subtle.constant_time_compare(supplied, expected)
        end

        if @verify_session_token
          return false unless session_token = token_store.read(context)
          return false unless Crypto::Subtle.constant_time_compare(supplied, session_token)
        end

        true
      end

      # The CSRF token for forms and AJAX requests: the browser's own while it is valid, so its other open pages keep
      # working, else a new one. Issuing one sets the token cookie, so a response that already
      # carries it gets that token again: another would replace the cookie and leave the token printed before stale.
      def token(context : HTTP::Server::Context) : String
        if issued = issued_token(context)
          return issued
        end

        case @strategy
        when .synchronizer_token?
          generate_synchronizer_token(context)
        when .signed_double_submit?
          generate_signed_double_submit_token(context)
        when .double_submit?
          generate_double_submit_token(context)
        else
          ""
        end
      end

      # Generate HTML hidden input with CSRF token
      def tag(context : HTTP::Server::Context) : String
        tag(token(context))
      end

      # The hidden input for `token_value`, a token already issued for this request.
      def tag(token_value : String) : String
        %Q(<input type="hidden" name="#{@param_name}" value="#{HTML.escape(token_value)}" />)
      end

      # Generate meta tag with CSRF token for AJAX requests
      def metatag(context : HTTP::Server::Context) : String
        metatag(token(context))
      end

      # The meta tag for `token_value`, a token already issued for this request.
      def metatag(token_value : String) : String
        %Q(<meta name="#{@param_name}" content="#{HTML.escape(token_value)}" />)
      end

      # SYNCHRONIZER TOKEN PATTERN
      # Token stored in session/cookie, compared with submitted token

      private def validate_synchronizer_token(context : HTTP::Server::Context) : Bool
        # No stored token, no match: the body is not read for a request that cannot pass.
        return false unless session_token = token_store.read(context)
        return false unless request_token = extract_token_from_request(context)

        # Constant-time comparison to prevent timing attacks
        Crypto::Subtle.constant_time_compare(request_token, session_token)
      end

      private def generate_synchronizer_token(context : HTTP::Server::Context) : String
        # Generate or retrieve existing token from the token store. A token cookie already on the response is one
        # `issued_token` did not reuse (deleted, expired, another path): the request's cookie it replaces is not handed out.
        replaced = token_store.is_a?(CookieTokenStore) && context.response.cookies.has_key?(@cookie_name)
        if !replaced && (existing_token = token_store.read(context))
          existing_token
        else
          new_token = Random::Secure.urlsafe_base64(TOKEN_LENGTH)
          token_store.write(context, new_token)
          new_token
        end
      end

      # SIGNED DOUBLE SUBMIT COOKIE PATTERN (RECOMMENDED)
      # Token is HMAC-signed with secret, cookie and form token must match

      private def validate_signed_double_submit(context : HTTP::Server::Context) : Bool
        return false unless cookie_token = extract_token_from_cookie(context)
        # A cookie that is not a token this handler signed is refused before any body is read for the request's token.
        return false unless verify_hmac_token(cookie_token)
        return false unless request_token = extract_token_from_request(context)

        # Both tokens must be identical (and the cookie's signature was checked above)
        Crypto::Subtle.constant_time_compare(request_token, cookie_token)
      end

      private def generate_signed_double_submit_token(context : HTTP::Server::Context) : String
        # A token in the second half of its life is replaced, so one just printed is good for at least the other half
        if current = reusable_token(context) { |token| verify_hmac_token(token, max_age: @cookie_max_age // 2) }
          return current
        end

        # Generate base token
        base_token = Random::Secure.urlsafe_base64(TOKEN_LENGTH)
        timestamp = Clock.now.to_unix.to_s

        # Create HMAC signature
        data = "#{base_token}:#{timestamp}"
        signature = create_hmac_signature(data)

        # Combine into final token
        signed_token = "#{base_token}:#{timestamp}:#{signature}"

        # Set cookie with same token
        set_token_cookie(context, signed_token)

        signed_token
      end

      # DOUBLE SUBMIT COOKIE PATTERN (SIMPLE, NOT RECOMMENDED)
      # Token in cookie must match token in form/header

      private def validate_double_submit(context : HTTP::Server::Context) : Bool
        return false unless cookie_token = extract_token_from_cookie(context)
        return false unless request_token = extract_token_from_request(context)

        # Simple comparison (vulnerable to subdomain attacks)
        Crypto::Subtle.constant_time_compare(request_token, cookie_token)
      end

      private def generate_double_submit_token(context : HTTP::Server::Context) : String
        if current = reusable_token(context) { true }
          return current
        end

        token = Random::Secure.urlsafe_base64(TOKEN_LENGTH)
        set_token_cookie(context, token)
        token
      end

      # The token of the request's cookie when the block accepts it, set again on the response: a new one would replace
      # the cookie and leave the forms of the browser's other pages with a token that no longer matches. Not when the
      # response already deletes or replaces that cookie (`issued_token`).
      private def reusable_token(context : HTTP::Server::Context, & : String -> Bool) : String?
        return unless context.request.headers.has_key?("Cookie")
        return if context.response.cookies.has_key?(@cookie_name)
        current = extract_token_from_cookie(context).presence
        return unless current && yield(current)
        set_token_cookie(context, current)
        current
      end

      # HELPER METHODS

      # The request's token: the header, else the form field. Never the query string: a URL is logged, kept in
      # the browser's history and sent as a `Referer`, so a token in it leaks.
      private def extract_token_from_request(context : HTTP::Server::Context) : String?
        # Try header first (for AJAX requests)
        if token = context.request.headers[@header_name]?
          return token
        end

        # Try form data for POST requests
        if context.request.method.upcase.in?(UNSAFE_METHODS)
          extract_token_from_form(context)
        end
      end

      # Extract token from form data. Only a body that carries the token in a form is read, and never past
      # `max_form_size` or `upload.max_file_size` (`BodyTooLarge`); the endpoint still gets the whole body afterwards.
      private def extract_token_from_form(context : HTTP::Server::Context) : String?
        content_type = context.request.headers["Content-Type"]?.try(&.downcase)
        return unless content_type
        return unless body = context.request.body

        if content_type.starts_with?("application/x-www-form-urlencoded")
          form_token(context, body)
        elsif content_type.starts_with?("multipart/form-data")
          multipart_token(context, body)
        end
      end

      private def form_token(context : HTTP::Server::Context, body : IO) : String?
        limit = {Azu.current_config.upload.max_file_size, @max_form_size}.min
        raise BodyTooLarge.new if declared_length(context.request).try { |length| length > limit }

        buffer = IO::Memory.new
        IO.copy(IO::Sized.new(body, read_size: limit.to_i64 + 1), buffer)
        raise BodyTooLarge.new if buffer.size > limit

        bytes = buffer.to_slice
        context.request.body = IO::Memory.new(bytes)
        begin
          Params::Form.parse_encoded(String.new(bytes))[@param_name]?
        rescue Params::TooLarge
          raise BodyTooLarge.new # too many pairs: refused like a body over the size limit, before the pairs exist
        end
      end

      private def multipart_token(context : HTTP::Server::Context, body : IO) : String?
        # No size check here: `upload.max_file_size` applies to each file of a multipart body, which the endpoint
        # enforces as it parses; this only looks at the first bytes.
        boundary = boundary_of(context.request.headers["Content-Type"]?)
        preamble, token = scan_preamble(body, boundary, @param_name)
        context.request.body = ReplayedBody.new(preamble, body)
        token
      end

      # Reads *io* in small steps until the walk over the multipart parts has decided (found the field, met a file,
      # run out of parts or of MULTIPART_SCAN_LIMIT bytes) and returns what was read with the value. A client that
      # sends the token part and then stalls is not waited for.
      private def scan_preamble(io : IO, boundary : String?, name : String) : {Bytes, String?}
        buffer = Bytes.new(MULTIPART_SCAN_LIMIT)
        filled = 0
        parsed = 0
        walked = 0
        loop do
          count = io.read(buffer[filled, Math.min(4096, MULTIPART_SCAN_LIMIT - filled)])
          filled += count
          # The walk starts over from the first byte, so it runs on a schedule that does not depend on how the client
          # slices its writes: after every read until the walks have covered WALK_BUDGET bytes in all (a head of any
          # size that arrives in a few reads is decided as soon as it is there), then each time the buffer has grown by
          # a quarter. The work for a whole request is a constant, not once per read.
          next unless count == 0 || filled == MULTIPART_SCAN_LIMIT || walked + filled <= WALK_BUDGET || filled - parsed >= Math.max(512, parsed // 4)
          parsed = filled
          walked += filled
          return {buffer[0, filled], nil} unless boundary
          token, decided = CSRF.scan_multipart(buffer[0, filled], boundary, name)
          return {buffer[0, filled], token} if decided || count == 0 || filled == MULTIPART_SCAN_LIMIT
        end
      end

      private def declared_length(request : HTTP::Request) : UInt64?
        request.headers["Content-Length"]?.try(&.to_u64?)
      end

      private def boundary_of(content_type : String?) : String?
        return unless content_type
        MIME::MediaType.parse(content_type)["boundary"]?.try(&.presence)
      rescue MIME::Error
        nil
      end

      # The value of the multipart field *name* in *preamble* (the first bytes of a body), or nil; see `scan_multipart`.
      def self.multipart_field(preamble : Bytes, boundary : String, name : String) : String?
        scan_multipart(preamble, boundary, name)[0]
      end

      # Walks the parts of *preamble* once, front to back, looking at each byte a bounded number of times (so 64 KB of
      # tiny parts cost no more than 64 KB of anything else): the value of the field *name* and whether the walk is
      # decided. It ends without a token at the first part that is a file (it has a `filename`), at more than
      # MULTIPART_MAX_PARTS parts, at a part with a repeated or missing `name`, and at a field whose `name` is given
      # twice. It is undecided when *preamble* ends first: more bytes could still bring the field. So the token field has
      # to come before the files in the form, and a `_csrf` placed after an upload is not found.
      def self.scan_multipart(preamble : Bytes, boundary : String, name : String) : {String?, Bool}
        delimiter = "--#{boundary}".to_slice
        position = delimiter_at_line_start(preamble, delimiter, 0) || return {nil, false}
        MULTIPART_MAX_PARTS.times do
          position += delimiter.size
          return {nil, true} if closing?(preamble, position)
          head = part_head(preamble, position) || return {nil, false}
          params = head.params
          return {nil, true} if params.nil? || params.has_key?("filename") || params.has_key?("filename*")
          if params["name"]? == name
            value = first_line(preamble, head.value_start) || return {nil, false}
            return {value, true}
          end
          position = delimiter_at_line_start(preamble, delimiter, head.value_start) || return {nil, false}
        end
        {nil, true}
      end

      private def self.closing?(bytes : Bytes, position : Int32) : Bool
        position + 1 < bytes.size && bytes[position] == '-'.ord && bytes[position + 1] == '-'.ord
      end

      private record Head, params : Hash(String, String)?, value_start : Int32

      # Longest header line looked at and most header lines in a part: a part with more is not a form field of ours.
      MAX_HEADER_LINE  = 1024
      MAX_HEADER_LINES =   16

      # The header lines of the part that starts after the line break that follows *position* (just past a delimiter);
      # nil when they do not end in *bytes* (more bytes are needed).
      private def self.part_head(bytes : Bytes, position : Int32) : Head?
        line_start = (index_of(bytes, '\n'.ord.to_u8, position) || return) + 1
        disposition = nil.as(String?)
        MAX_HEADER_LINES.times do
          line_end = index_of(bytes, '\n'.ord.to_u8, line_start) || return
          line = bytes[line_start, line_end - line_start]
          line = line[0, line.size - 1] if line.size > 0 && line[line.size - 1] == '\r'.ord
          return Head.new(disposition.try { |text| disposition_params(text) }, line_end + 1) if line.empty?
          disposition = String.new(line) if line.size <= MAX_HEADER_LINE && disposition_line?(line)
          line_start = line_end + 1
        end
        nil
      end

      # The value of a token field: its first line. A token has no line break, so nothing after one is read, and the
      # field does not have to be followed by its delimiter (a client that stalls there is not waited for).
      private def self.first_line(bytes : Bytes, from : Int32) : String?
        return if from > bytes.size
        rest = bytes[from..]
        stop = rest.index { |byte| byte == '\r'.ord || byte == '\n'.ord } || return
        String.new(rest[0, stop])
      end

      private def self.disposition_line?(line : Bytes) : Bool
        prefix = "content-disposition:"
        line.size >= prefix.size && prefix.each_char.with_index.all? { |char, index| (line[index] | 0x20) == char.ord }
      end

      private def self.index_of(bytes : Bytes, byte : UInt8, from : Int32) : Int32?
        return if from >= bytes.size
        bytes[from..].index(byte).try { |found| found + from }
      end

      # The first delimiter at the start of a line at or after *from*, which is itself a line start (the body may open
      # with a preamble before the first one).
      private def self.delimiter_at_line_start(bytes : Bytes, delimiter : Bytes, from : Int32) : Int32?
        position = from
        while position < bytes.size
          return position if matches?(bytes, delimiter, position)
          next_break = index_of(bytes, '\n'.ord.to_u8, position) || return
          position = next_break + 1
        end
      end

      private def self.matches?(bytes : Bytes, delimiter : Bytes, position : Int32) : Bool
        return false if position + delimiter.size > bytes.size
        delimiter.each_with_index { |byte, index| return false unless bytes[position + index] == byte }
        true
      end

      # The `name`, `filename` ... parameters of the part's Content-Disposition header, with quotes honoured;
      # nil when it has none, is not `form-data`, or repeats a parameter (two parsers could pick different ones).
      private def self.disposition_params(headers : String) : Hash(String, String)?
        line = headers.each_line.find(&.downcase.starts_with?("content-disposition:")) || return
        pieces = split_params(line.partition(':')[2])
        return unless pieces.shift?.try(&.strip.downcase) == "form-data"

        params = {} of String => String
        pieces.each do |piece|
          key, separator, value = piece.partition('=')
          next if separator.empty?
          key = key.strip.downcase
          return if params.has_key?(key)
          params[key] = value.strip.lchop('"').rchop('"')
        end
        params
      end

      private def self.split_params(text : String) : Array(String)
        pieces = [] of String
        start = 0
        quoted = false
        text.each_char_with_index do |char, index|
          quoted = !quoted if char == '"'
          if char == ';' && !quoted
            pieces << text[start...index]
            start = index + 1
          end
        end
        pieces << text[start..]
        pieces
      end

      # Extract token from cookie
      private def extract_token_from_cookie(context : HTTP::Server::Context) : String?
        cookie_token(context)
      end

      protected def cookie_token(context : HTTP::Server::Context) : String?
        cookies = HTTP::Cookies.from_client_headers(context.request.headers)
        cookies[@cookie_name]?.try(&.value)
      end

      # The token cookie `set_token_cookie` put on this response: live, non-empty and for no narrower path than it
      # gives. A token kept elsewhere (a synchronizer token store that is not the cookie) is never read from the response.
      private def issued_token(context : HTTP::Server::Context) : String?
        return if @strategy.synchronizer_token? && !token_store.is_a?(CookieTokenStore)
        cookie = context.response.cookies[@cookie_name]?
        cookie.value if cookie && !cookie.expired? && !cookie.value.empty? && (cookie.path || "/") == "/"
      end

      # Set CSRF token cookie. `Path=/`: without a path the browser keeps it for the directory of the page that
      # issued it (RFC 6265 default-path), and a form posting outside that directory is refused. `Secure` when the
      # request came over TLS: terminated here (`config.tls?`) or at a trusted proxy that says so (`X-Forwarded-Proto`).
      protected def set_token_cookie(context : HTTP::Server::Context, token : String)
        cookie = HTTP::Cookie.new(
          name: @cookie_name,
          value: token,
          path: "/",
          max_age: Time::Span.new(seconds: @cookie_max_age),
          secure: @secure_cookies && (forwarded_scheme(context) == "https" || Azu.current_config.tls?),
          http_only: true,
          samesite: @cookie_same_site
        )

        context.response.cookies << cookie
      end

      # Create HMAC signature for token
      private def create_hmac_signature(data : String) : String
        digest = OpenSSL::HMAC.digest(:sha256, secret_key, data)
        Base64.urlsafe_encode(digest)
      end

      # Verify HMAC signature
      private def verify_hmac_token(token : String, max_age : Int32 = @cookie_max_age) : Bool
        parts = token.split(":")
        return false unless parts.size == 3

        base_token, timestamp, signature = parts

        # Check token age (optional, prevents replay attacks)
        begin
          token_time = Time.unix(timestamp.to_i64)
          return false if (Clock.now - token_time).total_seconds > max_age
        rescue ArgumentError | OverflowError
          return false
        end

        # Verify signature
        expected_signature = create_hmac_signature("#{base_token}:#{timestamp}")
        Crypto::Subtle.constant_time_compare(signature, expected_signature)
      end

      # Origin validation: the `Origin` header, else the `Referer`, names the origin the request is served under
      # (`X-Forwarded-Proto`, else https when this app terminates TLS; `X-Forwarded-Host`, else `Host`). Origins
      # compare by scheme, host and effective port, so `http://example.com` and `http://example.com:80` are the same.
      # A server that cannot tell its scheme (plain HTTP, no `X-Forwarded-Proto`: a TLS proxy that forwards only
      # `Host`) accepts the host under either scheme. An `Origin: null` (a sandboxed frame, a cross-site redirect, a
      # page sent with `Referrer-Policy: no-referrer`) names no origin and never matches.
      # `call` applies it to every state-changing request that names an origin (`check_origin`).
      def validate_origin(context : HTTP::Server::Context) : Bool
        headers = context.request.headers
        return false unless source = headers["Origin"]? || headers["Referer"]?
        CSRF.same_origin?(context.request, source)
      end

      # Whether *source* (an `Origin` or `Referer` value) names the origin *request* is served under, by the rules of
      # `validate_origin`. `Handler::CORS` asks it too: a page's requests to its own origin are not cross-origin.
      def self.same_origin?(request : HTTP::Request, source : String) : Bool
        return false unless host = ClientAddress.forwarded(request, "X-Forwarded-Host") || request.headers["Host"]?
        return false unless origin = origin_of(source)

        scheme = ClientAddress.forwarded(request, "X-Forwarded-Proto").try(&.downcase)
        if scheme ||= (Azu.current_config.tls? ? "https" : nil)
          origin == origin_of("#{scheme}://#{host}")
        else
          origin == origin_of("http://#{host}") || origin == origin_of("https://#{host}")
        end
      end

      # True when the request says where it comes from (`validate_origin` can judge it).
      private def names_origin?(context : HTTP::Server::Context) : Bool
        headers = context.request.headers
        headers.has_key?("Origin") || headers.has_key?("Referer")
      end

      # The scheme a trusted proxy forwarded the request from, lowercased; nil without a trusted IP peer.
      private def forwarded_scheme(context : HTTP::Server::Context) : String?
        ClientAddress.forwarded(context.request, "X-Forwarded-Proto").try(&.downcase)
      end

      # `scheme://host[:port]` of a URL, the port only when it is not the scheme's default; nil when it has no
      # scheme or host.
      private def self.origin_of(url : String) : String?
        uri = URI.parse(url)
        return unless (scheme = uri.scheme.try(&.downcase)) && (host = uri.host.try(&.downcase))
        default = URI.default_port(scheme)
        port = uri.port || default
        port == default ? "#{scheme}://#{host}" : "#{scheme}://#{host}:#{port}"
      rescue URI::Error
        nil
      end
    end
  end
end
