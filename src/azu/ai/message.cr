require "json"

module Azu
  module AI
    # One turn of a conversation.
    struct Message
      enum Role
        User
        Assistant
      end

      include JSON::Serializable

      getter role : Role
      getter text : String
      # The tools the model asked for in this turn of its own.
      getter calls : Array(ToolCall) = [] of ToolCall
      # What those tools gave, in the turn after it.
      getter results : Array(ToolResult) = [] of ToolResult
      # A turn of the model as its provider wrote it. It goes back unchanged: a provider refuses an edited history.
      getter raw : JSON::Any?

      def initialize(@role : Role, @text : String, @calls = [] of ToolCall, @results = [] of ToolResult, @raw : JSON::Any? = nil)
      end

      def self.user(text : String) : Message
        new(Role::User, text)
      end

      def self.assistant(text : String) : Message
        new(Role::Assistant, text)
      end

      # :nodoc: Whether there is something to send.
      def empty? : Bool
        text.blank? && results.empty? && raw.nil? && calls.empty?
      end

      # :nodoc: As every provider writes a turn that is only text.
      def write_text(json : JSON::Builder) : Nil
        json.object do
          json.field "role", role.to_s.downcase
          json.field "content", text
        end
      end
    end

    # A tool the model may ask for: its name as the provider is told, and the JSON Schema of its arguments.
    record ToolSpec, name : String, description : String, schema : JSON::Any do
      include JSON::Serializable
    end

    # A tool the model asked for. *arguments* is nil when it did not write a JSON object.
    record ToolCall, id : String, name : String, arguments : Hash(String, JSON::Any)? do
      include JSON::Serializable
    end

    # What the model is told a tool gave.
    record ToolResult, id : String, text : String, error : Bool = false do
      include JSON::Serializable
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
      # The tools the model may ask for (`Azu::AI::Assistant`).
      getter tools : Array(ToolSpec)

      def initialize(@model : String, @messages : Array(Message), @system : String? = nil, @schema : OpenAPI::Map? = nil,
                     @schema_name : String? = nil, @effort : String? = nil, @max_tokens : Int32 = 16_000, @tools = [] of ToolSpec)
        raise ArgumentError.new("The conversation must end with a message of the user") unless @messages.last?.try(&.role.user?)
        raise ArgumentError.new("A message has no text") if @messages.any?(&.empty?)
        raise ArgumentError.new("max_tokens must be positive") unless @max_tokens > 0
      end

      # The text of the last message: the question itself.
      def prompt : String
        messages.last.text
      end

      # The same request with more turns after it.
      def continued(*turns : Message) : Request
        Request.new(model, messages + turns.to_a, system, schema, schema_name, effort, max_tokens, tools)
      end

      # All of it, which is what its digest is made of: another system prompt or schema is another question.
      def to_json(json : JSON::Builder) : Nil
        json.object do
          json.field "system", system
          json.field "messages" do
            json.array { messages.each { |message| tools.empty? ? message.write_text(json) : message.to_json(json) } }
          end
          json.field("schema") { (map = schema) ? OpenAPI.write(map, json) : json.null }
          json.field "effort", effort
          json.field "max_tokens", max_tokens
          json.field "tools", tools unless tools.empty?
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
      ToolUse
      Other
    end

    # What came back over the wire: only an answer when the model `Finished`. The tokens were spent either way.
    # *calls* are the tools the model asked for, when it stopped for `ToolUse`; *raw* its turn as the provider wrote it.
    record Reply, answer : Answer, stop : Stop = Stop::Finished, calls : Array(ToolCall) = [] of ToolCall, raw : JSON::Any? = nil do
      include JSON::Serializable
    end
  end
end
