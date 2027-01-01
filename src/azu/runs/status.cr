require "json"

module Azu
  module Runs
    # What a run is doing, as a person or an agent may be shown it: no input or output values (they can hold
    # anything), only names, states, attempts and errors.
    struct Status
      include JSON::Serializable

      # One step of the run.
      struct Step
        include JSON::Serializable

        getter id : String
        # pending, scheduled, running, waiting, retry_wait, completed, failed, skipped, cancelled.
        getter state : String
        getter attempts : Int32
        getter error : String?

        def initialize(@id, @state, @attempts, @error)
        end
      end

      # The `approval` step the run waits on: who may decide it is the application's to say.
      struct Waiting
        include JSON::Serializable

        getter step : String
        # Unix milliseconds the wait started.
        getter since : Int64?

        def initialize(@step, @since)
        end
      end

      getter id : String
      getter name : String
      # pending, running, completed, failed, terminated, cancelled, timed_out, continued_as_new.
      getter status : String
      getter actor : Actor?
      getter steps : Array(Step)
      getter waiting : Waiting?
      # Why the run failed, when it did.
      getter error : String?

      def initialize(@id, @name, @status, @actor, @steps, @waiting, @error)
      end

      def done? : Bool
        !%w[pending running].includes?(status)
      end

      def self.of(state : JoobQPro::Workflows::State) : Status
        steps = state.steps.map do |id, step|
          Step.new(id, step.status.to_s.underscore, step.attempt, message(step.error))
        end
        waiting = state.steps.find do |id, step|
          step.status.waiting? && step.kind == "signal" && Runs.gate?(state.name, id)
        end.try { |(id, step)| Waiting.new(id, step.scheduled_at) }
        new(state.workflow_id, state.name, state.status.to_s.underscore, Actor.from(state.search_attributes), steps,
          waiting, message(state.failure))
      end

      # "type: message", without a backtrace, at most 500 characters.
      private def self.message(error : JSON::Any?) : String?
        error = error || return
        return if error.raw.nil?
        return error.as_s[0, 500] if error.as_s? # a cancellation's reason
        fields = error.as_h? || return error.to_json[0, 500]
        text = fields["message"]?.try(&.as_s?) || error.to_json
        type = fields["type"]?.try(&.as_s?)
        (type && !type.ends_with?("NonRetryableError") ? "#{type}: #{text}" : text)[0, 500]
      end
    end
  end
end
