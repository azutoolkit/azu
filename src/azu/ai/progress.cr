module Azu
  module AI
    # How a streamed answer is getting on, as a page is told: `AI.stream(socket, ...)` sends it to a Spark component, and
    # `AI.events` says the same in the events of a stream. An error is a word and a fixed sentence, never the provider's own.
    struct Progress
      include JSON::Serializable

      TOPIC = "@azu-ai"

      enum State
        Writing
        Done
        Failed
      end

      # Everything the model has written so far.
      getter text : String
      getter state : State
      # Why it failed: `declined` (throw the text away), `cut_off`, `busy` or `failed`; and a sentence for the page.
      getter reason : String?
      getter message : String?

      def initialize(@text : String, @state : State, @reason : String? = nil, @message : String? = nil)
      end

      # The progress a `handle_info` was sent; nil for any other message.
      def self.from?(message : PubSub::Message) : Progress?
        from_json(message.payload) if message.topic == TOPIC
      rescue JSON::ParseException
        nil
      end

      def writing? : Bool
        state.writing?
      end

      def done? : Bool
        state.done?
      end

      def failed? : Bool
        state.failed?
      end

      # :nodoc: The word and the sentence for an error.
      def self.explain(error : Exception) : Tuple(String, String)
        case error
        when Declined    then {"declined", "The model declined to answer."}
        when CutOff      then {"cut_off", "The answer became too long and was cut off."}
        when Unavailable then {"busy", "The model cannot be reached right now. Try again later."}
        else                  {"failed", "The answer could not be written."}
        end
      end
    end

    # :nodoc: Logs what went wrong with an answer that a page was only told a word about.
    def self.log_failure(error : Exception) : Nil
      Azu.current_config.log.error(exception: error) { "A streamed answer failed" }
    end

    # :nodoc: Runs the block, in a fiber spawned for it, under the id of the request that asked.
    def self.under(parent : RequestContext::Info?, & : ->) : Nil
      return yield unless parent
      RequestContext.with(parent.request_id, method: parent.method, path: parent.path, endpoint: parent.endpoint) { yield }
    end
  end
end
