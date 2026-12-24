require "./ai"

module Azu
  module AI
    # Answers in place of a model, and keeps what it was asked.
    class Fake < Client
      getter requests = [] of Request

      def initialize(&@block : Request -> String | Answer | Reply)
      end

      def ask(request : Request) : Reply
        @requests << request
        case said = @block.call(request)
        in Reply  then said
        in Answer then Reply.new(said)
        in String then Reply.new(Answer.new(said, request.model))
        end
      end

      # The text word by word, whatever the model's reason to stop.
      def stream(request : Request, handle : Handle, & : String ->) : Reply
        handle.check
        reply = ask(request)
        handle.tokens_in, handle.tokens_out = reply.answer.tokens_in, reply.answer.tokens_out
        reply.answer.text.split(/(?<=\s)(?=\S)/) do |word|
          yield word unless word.empty?
          handle.check
        end
        reply
      end
    end

    # Installs a fake for specs, until `unfake`. The block gets each `Request` and gives the text of the answer (the
    # JSON, for a typed one), an `Answer` or a `Reply`; it may raise, `Azu::AI::Unavailable` for example.
    #
    # ```
    # model = Azu::AI.fake { |request| request.prompt.includes?("refund") ? "billing" : "other" }
    # post "/tickets", ...
    # model.requests.first.system.should eq "You sort tickets."
    # ```
    def self.fake(&block : Request -> String | Answer | Reply) : Fake
      @@faked = Fake.new(&block)
    end

    # A fake's answer that asks for a tool, by the name the model is told:
    #
    # ```
    # Azu::AI.fake do |request|
    #   request.messages.last.results.empty? ? Azu::AI.use("expenses_submit", {amount_cents: 1250}) : "Filed."
    # end
    # ```
    #
    # `and_use` on the reply asks for another one in the same turn.
    def self.use(tool : String, arguments = {} of String => String, text : String = "") : Reply
      Reply.new(Answer.new(text), Stop::ToolUse).and_use(tool, arguments)
    end

    struct Reply
      def and_use(tool : String, arguments = {} of String => String) : Reply
        call = ToolCall.new("call_#{Random.rand(Int32::MAX)}", tool, JSON.parse(arguments.to_json).as_h)
        Reply.new(answer, Stop::ToolUse, calls + [call])
      end
    end

    def self.unfake : Nil
      @@faked = nil
      config.client = nil
    end

    @@faked : Fake?

    # :nodoc:
    def self.faked? : Fake?
      @@faked
    end

    class Configuration
      # The fake answers for every app of the process: a request is served with the configuration of its own app.
      def client : Client
        AI.faked? || previous_def
      end
    end
  end
end
