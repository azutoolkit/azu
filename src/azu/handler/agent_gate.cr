require "http/server/handler"
require "json"
require "../auth/agent"
require "../auth/agent_token"
require "../auth/origin"
require "./client_address"
require "./authentication"
require "./throttle/store"
require "./throttle/memory"

module Azu
  module Handler
    # Stands in front of the paths an app opens to its AI agents (`/mcp`, `/api/v1/`): a request there gets past only
    # with the bearer token of an agent `lookup` knows, and that agent (an `Auth::Agent`) is then the request's
    # principal. It answers before the body is read and before the router says which paths exist.
    #
    # - It never looks at a cookie, so a browser signed in to the app cannot be made to act as an agent, and the
    #   CSRF checks do not apply (`Auth::Agent#auth_scheme` is `:agent`).
    # - A page of another site (an `Origin` that is not this host or one of `allowed_origins`) gets `403 forbidden_origin`.
    # - A missing or unknown token gets `401 unauthorized` with `WWW-Authenticate`; too many from one address,
    #   `429 too_many_requests` (`failure_limits`). An agent over `rate_limits` gets 429 too, with `Retry-After`.
    # - Its own answers are `{"error": {"code", "message"}}` with `Cache-Control: no-store`, and it asks the rest of
    #   the chain for JSON, so the errors of the router and the endpoints come in the same shape.
    #
    # Put it before `Handler::Authentication`, which keeps the principal it set. `paths` ending in `/` are prefixes;
    # the others are exact.
    #
    # ```
    # gate = Azu::Handler::AgentGate.new(paths: ["/mcp", "/api/v1/"], prefix: "vtg_",
    #   public_paths: ["/api/v1/openapi.json"]) do |token, _context|
    #   Agents.find_by_digest(Azu::Auth::AgentToken.digest(token)).try(&.principal)
    # end
    # ```
    class AgentGate
      include HTTP::Handler
      include Auth::AuthenticationStage

      alias Lookup = Proc(String, HTTP::Server::Context, Auth::Agent?)
      alias Seen = Proc(Auth::Agent, HTTP::Server::Context, Nil)

      BEARER = /\ABearer +(\S+)\s*\z/i

      # Calls per minute for one agent, then 30 seconds of waiting.
      DEFAULT_RATE_LIMITS = Throttle::Limits.new(60, 30, 300)
      # Unknown tokens per minute from one address, then a minute of silence.
      DEFAULT_FAILURE_LIMITS = Throttle::Limits.new(60, 60, 20)

      getter paths : Array(String)
      getter public_paths : Array(String)

      def initialize(
        *,
        paths : Enumerable(String),
        @lookup : Lookup,
        @prefix : String? = nil,
        public_paths : Enumerable(String) = [] of String,
        allowed_origins : Enumerable(String) = [] of String,
        @rate_limits : Throttle::Limits? = DEFAULT_RATE_LIMITS,
        @failure_limits : Throttle::Limits? = DEFAULT_FAILURE_LIMITS,
        store : Throttle::Store? = nil,
        @realm : String = "agents",
        @unauthorized_message : String = "Send the agent's token as `Authorization: Bearer <token>`.",
        @on_seen : Seen? = nil,
        @config : Configuration? = nil,
      )
        raise ArgumentError.new("AgentGate needs at least one path") if paths.empty?
        @paths = paths.to_a
        @public_paths = public_paths.to_a
        @allowed_origins = allowed_origins.to_a
        @store = store || Throttle::Store::Memory.new
        @prefix.try { |prefix| Auth::AgentToken.generate(prefix) } # raises on a prefix no token can have
      end

      def self.new(
        *,
        paths : Enumerable(String),
        prefix : String? = nil,
        public_paths : Enumerable(String) = [] of String,
        allowed_origins : Enumerable(String) = [] of String,
        rate_limits : Throttle::Limits? = DEFAULT_RATE_LIMITS,
        failure_limits : Throttle::Limits? = DEFAULT_FAILURE_LIMITS,
        store : Throttle::Store? = nil,
        realm : String = "agents",
        unauthorized_message : String = "Send the agent's token as `Authorization: Bearer <token>`.",
        on_seen : Seen? = nil,
        config : Configuration? = nil,
        &lookup : String, HTTP::Server::Context -> Auth::Agent?
      ) : self
        new(paths: paths, lookup: lookup, prefix: prefix, public_paths: public_paths, allowed_origins: allowed_origins,
          rate_limits: rate_limits, failure_limits: failure_limits, store: store, realm: realm,
          unauthorized_message: unauthorized_message, on_seen: on_seen, config: config)
      end

      # Whether requests to `path` must carry an agent's token.
      def guarded?(path : String) : Bool
        return false if @public_paths.includes?(path)
        @paths.any? { |entry| entry.ends_with?('/') ? path.starts_with?(entry) : path == entry }
      end

      def call(context : HTTP::Server::Context)
        request = context.request
        return call_next(context) unless guarded?(request.path)
        unless Auth::Origin.allowed?(request, @allowed_origins)
          return refuse(context, 403, "forbidden_origin", "This endpoint is not for web pages of other sites.")
        end

        agent = token(request).try { |given| @lookup.call(given, context) }
        return unknown(context) unless agent
        if wait = over?("agent:#{agent.agent_id}", @rate_limits)
          return too_many(context, wait)
        end

        @on_seen.try(&.call(agent, context))
        context.principal = agent
        request.headers["Accept"] = "application/json"
        context.response.headers["Cache-Control"] = "no-store"
        call_next(context)
      end

      # Forgets every count (for specs).
      def reset : Nil
        @store.reset
      end

      private def token(request : HTTP::Request) : String?
        given = request.headers["Authorization"]?.try(&.match(BEARER)).try(&.[1]) || return
        return given unless prefix = @prefix
        given if Auth::AgentToken.shaped?(given, prefix)
      end

      private def unknown(context : HTTP::Server::Context) : Nil
        trusted = (@config || Azu.current_config).trusted_proxy_networks
        address = Handler::ClientAddress.of(context.request, trusted) || "unknown"
        if wait = over?("agent-auth:#{address}", @failure_limits)
          return too_many(context, wait)
        end
        context.response.headers["WWW-Authenticate"] = %(Bearer realm="#{@realm}")
        refuse(context, 401, "unauthorized", @unauthorized_message)
      end

      private def over?(key : String, limits : Throttle::Limits?) : Int32?
        limits.try { |counted| @store.hit(key, counted).retry_after }
      end

      private def too_many(context : HTTP::Server::Context, wait : Int32) : Nil
        context.response.headers["Retry-After"] = wait.to_s
        refuse(context, 429, "too_many_requests", "Too many calls. Try again in #{wait} seconds.")
      end

      private def refuse(context : HTTP::Server::Context, status : Int32, code : String, message : String) : Nil
        response = context.response
        response.status_code = status
        response.content_type = "application/json"
        response.headers["Cache-Control"] = "no-store"
        response.print({error: {code: code, message: message}}.to_json)
      end
    end
  end
end
