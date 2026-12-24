require "json"

module Azu
  module AI
    # One turn of a conversation.
    struct Message
      enum Role
        User
        Assistant
      end

      getter role : Role
      getter text : String

      def initialize(@role : Role, @text : String)
      end

      def self.user(text : String) : Message
        new(Role::User, text)
      end

      def self.assistant(text : String) : Message
        new(Role::Assistant, text)
      end

      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "role", role.to_s.downcase
          json.field "content", text
        end
      end
    end

    # What is asked, the same for every provider. A spec's fake is given one.
    struct Request
      getter model : String
      getter messages : Array(Message)
      getter system : String?
      # The JSON Schema the answer is held to, and the name of the contract it came from.
      getter schema : OpenAPI::Map?
      getter schema_name : String?
      getter effort : String?
      getter max_tokens : Int32

      def initialize(@model : String, @messages : Array(Message), @system : String? = nil, @schema : OpenAPI::Map? = nil,
                     @schema_name : String? = nil, @effort : String? = nil, @max_tokens : Int32 = 16_000)
        raise ArgumentError.new("The conversation must end with a message of the user") unless @messages.last?.try(&.role.user?)
        raise ArgumentError.new("A message has no text") if @messages.any?(&.text.blank?)
        raise ArgumentError.new("max_tokens must be positive") unless @max_tokens > 0
      end

      # The text of the last message: the question itself.
      def prompt : String
        messages.last.text
      end

      # The same request with more turns after it.
      def continued(*turns : Message) : Request
        Request.new(model, messages + turns.to_a, system, schema, schema_name, effort, max_tokens)
      end

      # All of it, which is what its digest is made of: another system prompt or schema is another question.
      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "system", system
          json.field "messages", messages
          json.field("schema") { (map = schema) ? OpenAPI.write(map, json) : json.null }
          json.field "effort", effort
          json.field "max_tokens", max_tokens
        end
      end
    end

    # What a model answered: its text, the model that wrote it (another one than asked, when the provider fell back) and
    # the tokens it counted.
    struct Answer
      include JSON::Serializable

      getter text : String
      getter model : String
      getter tokens_in : Int64
      getter tokens_out : Int64

      def initialize(@text : String, @model : String = "", @tokens_in : Int64 = 0_i64, @tokens_out : Int64 = 0_i64)
      end
    end

    # Why a model stopped writing.
    enum Stop
      Finished
      CutOff
      Declined
      SchemaFailed
      Other
    end

    # What came back over the wire: only an answer when the model `Finished`. The tokens were spent either way.
    record Reply, answer : Answer, stop : Stop = Stop::Finished
  end
end
