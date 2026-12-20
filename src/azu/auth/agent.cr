require "./principal"

module Azu
  module Auth
    # An AI agent as the caller of a request: on its own (a token the app gave it, see `Handler::AgentGate`) or for a
    # person (a token with an RFC 8693 `act` claim, issued by token exchange; see `Identity.from_claims`).
    #
    # `agent?` is true, so routes declared `humans_only!` refuse it and `require_delegation` asks that it acts for a
    # person. A `Policy` reads the same: `principal.agent?`, `principal.as?(Agent).try(&.delegator)`.
    #
    # ```
    # Azu::Auth::Agent.new("agent:reviewer", name: "reviewer", supervisor: "ada",
    #   permissions: ["reviews:read"])
    # ```
    class Agent < Identity
      # The person the agent acts for, when it acts for one (the token's subject).
      getter delegator : Principal?

      # Who answers for the agent (a login or an id), when the app records one.
      getter supervisor : String?

      # The OAuth client or program the agent runs as, when known (`act.client_id`, or what the app recorded).
      getter client : String?

      # The actors, the current one first: `act.sub`, then each nested `act.sub` (an agent that a second agent
      # handed work to names both).
      getter chain : Array(String)

      def initialize(
        id : String,
        name : String? = nil,
        roles = [] of String,
        permissions = [] of String,
        *,
        @delegator : Principal? = nil,
        @supervisor : String? = nil,
        @client : String? = nil,
        chain : Array(String)? = nil,
        auth_scheme : Symbol = :agent,
        metadata : Hash(String, String) = {} of String => String,
        claims : Hash(String, JSON::Any) = {} of String => JSON::Any,
        validator : Proc(HTTP::Server::Context, Bool)? = nil,
      )
        super(id, name, roles, permissions, auth_scheme: auth_scheme, mfa_verified: false, metadata: metadata,
          claims: claims, validator: validator)
        @chain = chain || [id]
      end

      # The agent's identifier (the same as `id`).
      def agent_id : String
        id
      end

      def agent? : Bool
        true
      end

      # True when the agent acts for a person.
      def delegated? : Bool
        !@delegator.nil?
      end

      # The agent a token's `act` claim names, acting for `person` with the token's roles and scope; nil when the
      # payload has no `act` with a `sub`.
      def self.from_act(
        payload : Hash(String, JSON::Any),
        person : Identity,
        *,
        auth_scheme : Symbol,
        validator : Proc(HTTP::Server::Context, Bool)?,
      ) : Agent?
        act = payload["act"]?.try(&.as_h?) || return
        actors = actor_chain(act)
        actor = actors.first? || return
        client = act["client_id"]?.try(&.as_s?) || person.client_id
        new(actor, act["name"]?.try(&.as_s?), person.roles, person.permissions,
          delegator: person, client: client, chain: actors, auth_scheme: auth_scheme,
          metadata: person.metadata, claims: payload, validator: validator)
      end

      # The `sub` of each nested `act`, outermost (the current actor) first. Stops at the first `act` without one,
      # and after 16 levels.
      private def self.actor_chain(act : Hash(String, JSON::Any)) : Array(String)
        actors = [] of String
        current = act
        16.times do
          sub = current["sub"]?.try(&.as_s?).presence || break
          actors << sub
          current = current["act"]?.try(&.as_h?) || break
        end
        actors
      end
    end
  end
end
