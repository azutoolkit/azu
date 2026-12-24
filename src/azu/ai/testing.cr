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
      fake = Fake.new(&block)
      config.client = fake
      fake
    end

    def self.unfake : Nil
      config.client = nil
    end
  end
end
