module Azu
  module AI
    class Assistant
      # How far one question may go. A limit is looked at between two steps: a step that has begun is finished.
      record Limits,
        # Requests to the model.
        steps : Int32 = 10,
        # Tool calls.
        calls : Int32 = 50,
        # Tokens in and out, the conversation counted again at every step, as the provider bills it.
        tokens : Int64 = 200_000_i64,
        time : Time::Span = 10.minutes,
        # The characters of a tool's result the model is given.
        result_size : Int32 = 50_000,
        # How long a person has to decide.
        decision_time : Time::Span = 1.day

      # One tool the model asked for, and what came of it.
      struct Call
        include JSON::Serializable

        enum Outcome
          # It waits for the person's decision, or has not started.
          Open
          Ok
          # The endpoint refused it or failed, or there is no such tool.
          Failed
          # The person said no.
          Declined
          # Something else was asked before it ran.
          Dropped
        end

        # The tool, and the name to show for it.
        getter tool : String
        getter title : String
        # Exactly what the endpoint is, or would be, given.
        getter arguments : Hash(String, JSON::Any)
        getter outcome : Outcome
        # What the endpoint answered, as the model was told.
        getter result : String?

        def initialize(@tool, @title, @arguments, @outcome = Outcome::Open, @result = nil)
        end

        def ok? : Bool
          outcome.ok?
        end
      end

      # How a question stands.
      struct Turn
        enum State
          Finished
          Waiting
          Limited
        end

        getter state : State
        # What the model wrote last.
        getter text : String
        # The tools that were asked for since the question, in order.
        getter calls : Array(Call)
        # While it waits: the calls to show the person, and the name their decision is made under.
        getter pending : Array(Call)
        getter question : String?
        # Which limit was reached: `steps`, `calls`, `tokens` or `time`.
        getter limit : String?
        getter tokens_in : Int64
        getter tokens_out : Int64

        def initialize(@state, @text, @calls, @pending, @question, @limit, @tokens_in, @tokens_out)
        end

        def finished? : Bool
          state.finished?
        end

        # A person must decide (`Assistant#decide`) before it goes on.
        def waiting? : Bool
          state.waiting?
        end

        # A limit was reached. What ran, ran; `Assistant#resume` goes on.
        def limited? : Bool
          state.limited?
        end
      end
    end
  end
end
