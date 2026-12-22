require "json"
require "../auth/agent"

module Azu
  module Runs
    # What a principal could do when work was handed to a run, without anything that proves it: no token, no
    # signature, no claims. A step that later acts for the caller, in a worker that never saw the request (an MCP
    # task calling its tool), gives the route `principal`, rebuilt from it, so the route's `requires:`, roles and
    # `authorize` decide as they would have for the request itself.
    #
    # The snapshot is what the caller could do at that moment. When that must be what it can do now (an agent
    # revoked since, an application's own principal class), set `Runs.config.principal` to load it again.
    class Snapshot
      include JSON::Serializable

      getter id : String
      getter name : String?
      getter roles : Array(String)
      # Permissions and scopes (an `Identity` keeps both in `permissions`).
      getter permissions : Array(String)
      getter? agent : Bool
      getter? mfa_verified : Bool
      getter amr : Array(String)
      getter acr : String?
      getter auth_scheme : String
      # For an agent: who it acts for, who answers for it, the program it runs as and the chain of actors.
      getter delegator : Snapshot?
      getter supervisor : String?
      getter client : String?
      getter chain : Array(String)

      def initialize(@id, @name, @roles, @permissions, @agent, @mfa_verified, @amr, @acr, @auth_scheme,
                     @delegator = nil, @supervisor = nil, @client = nil, @chain = [] of String)
      end

      def self.of(principal : Auth::Principal) : Snapshot
        agent = principal.as?(Auth::Agent)
        permissions = (principal.permissions.to_a + principal.scopes.to_a).map(&.to_s).uniq!
        new(principal.id, principal.name, principal.roles.map(&.to_s).to_a, permissions, principal.agent?,
          principal.mfa_verified?, principal.amr.map(&.to_s).to_a, principal.acr, principal.auth_scheme.to_s,
          agent.try(&.delegator).try { |person| of(person) }, agent.try(&.supervisor), agent.try(&.client),
          agent.try(&.chain) || [] of String)
      end

      # The principal again, as an `Auth::Agent` or an `Auth::Identity`. Its `valid?` is always true: nothing is
      # left to check it against.
      def principal : Auth::Principal
        if agent?
          Auth::Agent.new(id, name, roles, permissions, delegator: delegator.try(&.principal),
            supervisor: supervisor, client: client, chain: chain.empty? ? nil : chain, auth_scheme: :run)
        else
          Auth::Identity.new(id, name, roles, permissions, auth_scheme: :run, mfa_verified: mfa_verified?, amr: amr,
            acr: acr)
        end
      end
    end
  end
end
