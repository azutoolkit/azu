module Azu
  module Runs
    # The decision a person sent to an `approval` step: what that step's output is, and what later steps read with
    # `output(:step, :by)`.
    struct Decision
      include JSON::Serializable

      getter? approve : Bool
      # The approver's id.
      getter by : String
      getter note : String?
      # Unix milliseconds.
      getter at : Int64

      def initialize(@approve : Bool, @by : String, @note : String? = nil, @at : Int64 = Clock.now.to_unix_ms)
      end
    end

    # The step azu puts after each `approval`: it ends the run when the decision was no.
    class Decide
      def perform(input : Decision, context : JoobQPro::Workflows::ActivityContext) : Decision
        unless input.approve?
          reason = "declined by #{input.by}"
          reason += ": #{input.note}" if input.note.presence
          raise JoobQPro::Workflows::NonRetryableError.new(reason)
        end
        input
      end
    end

    # One `approval` step of a definition: its signal and who may decide it.
    record Gate, run : String, step : String, signal : String, by : Access::Requirement?

    @@gates = {} of {String, String} => Gate
    @@gates_lock = Mutex.new

    # :nodoc:
    def self.gate(run : String, step : String, by : Access::Requirement?) : Gate
      gate = Gate.new(run, step, "approval-#{step}", by)
      @@gates_lock.synchronize { @@gates[{run, step}] = gate }
      gate
    end

    # The `approval` step `step` of the run definition `run`, or nil.
    def self.gate?(run : String, step : String) : Gate?
      @@gates_lock.synchronize { @@gates[{run, step}]? }
    end

    # The step id of the decision azu adds after the `approval` step `step`.
    def self.decision_step(step : String) : String
      "#{step}-decision"
    end
  end
end

module JoobQPro::Workflows
  abstract class FlowBuilder
    # Waits for a person's decision (`Azu::Runs.approve`), for at most `timeout`. The decision is the step's output
    # (`Azu::Runs::Decision`: `approve`, `by`, `note`, `at`); a no, or no answer in time, fails the run. `by` is
    # what the approver must satisfy (any person by default; an agent never approves). With `only_if` the step,
    # and its decision, run only when the condition holds.
    def approval(id : String | Symbol, timeout : Time::Span? = nil, after = [] of String,
                 by : Azu::Access::Requirement? = nil, only_if : Reference | String? = nil) : Nil
      gate = Azu::Runs.gate(@draft.name, id.to_s, by)
      wait_for(id, signal: gate.signal, after: after, timeout: timeout, only_if: only_if)
      step Azu::Runs.decision_step(id.to_s), Azu::Runs::Decide, input: output(id), after: [id.to_s], only_if: only_if
    end
  end
end
