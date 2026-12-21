require "json"

module Azu
  module Runs
    # Who started a run, as it was when the run started: what the run's steps act on behalf of. It is kept on the
    # run as search attributes (written with the start, in one step), so it survives restarts and can be searched.
    # It holds identifiers only, never a token; an application that must know whether the principal is still
    # allowed asks `Runs.config.actor_check` with them.
    struct Actor
      include JSON::Serializable

      # The principal's id (`Auth::Principal#id`); for an agent, the agent's id.
      getter id : String
      getter? agent : Bool
      # For an agent acting for a person (RFC 8693 `act`), that person's id.
      getter delegator : String?
      # The request that started the run, so a step's log lines and queries carry it.
      getter request_id : String?

      def initialize(@id : String, @agent : Bool = false, @delegator : String? = nil, @request_id : String? = nil)
      end

      def self.of(principal : Auth::Principal, request_id : String? = RequestContext.current_id) : Actor
        delegator = principal.as?(Auth::Agent).try(&.delegator).try(&.id)
        new(principal.id, principal.agent?, delegator, request_id.presence)
      end

      # The search attributes that carry it (`ATTRIBUTES` names them).
      def attributes : Hash(String, JSON::Any)
        values = {ACTOR => JSON::Any.new(id), AGENT => JSON::Any.new(agent?)} of String => JSON::Any
        delegator.try { |value| values[DELEGATOR] = JSON::Any.new(value) }
        request_id.try { |value| values[REQUEST] = JSON::Any.new(value) }
        values
      end

      # The actor a run's search attributes describe, or nil for a run azu/runs did not start.
      def self.from(attributes : Hash(String, JSON::Any)) : Actor?
        id = attributes[ACTOR]?.try(&.as_s?) || return
        new(id, attributes[AGENT]?.try(&.as_bool?) || false, attributes[DELEGATOR]?.try(&.as_s?),
          attributes[REQUEST]?.try(&.as_s?))
      end

      # Whether `principal` is this actor, or the person this actor (an agent) acts for.
      def owned_by?(principal : Auth::Principal) : Bool
        principal.id == id || (!principal.agent? && principal.id == delegator)
      end

      ACTOR     = "azu_actor"
      AGENT     = "azu_agent"
      DELEGATOR = "azu_delegator"
      REQUEST   = "azu_request"
      # Every attribute azu/runs registers, with its type.
      ATTRIBUTES = {
        ACTOR     => JoobQPro::Workflows::AttributeType::Keyword,
        AGENT     => JoobQPro::Workflows::AttributeType::Bool,
        DELEGATOR => JoobQPro::Workflows::AttributeType::Keyword,
        REQUEST   => JoobQPro::Workflows::AttributeType::Keyword,
      }
    end
  end
end
