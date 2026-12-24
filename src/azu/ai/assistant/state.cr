module Azu
  module AI
    class Assistant
      # :nodoc: What a conversation is, and all that `to_json` keeps of it.
      class State
        include JSON::Serializable

        getter person : String
        getter provider : String
        getter model : String
        getter system : String?
        getter effort : String?
        getter max_tokens : Int32
        # The tools as the model was told of them, each with its real name. They stay as they were when the conversation
        # began, also when the app changed since: a provider refuses a history whose tools are other ones.
        getter tools : Array({String, ToolSpec})
        getter confirm : Array(String)
        property messages : Array(Message) = [] of Message
        # What the tools of the last turn gave, as far as they ran.
        property results : Array(ToolResult?) = [] of ToolResult?
        # The calls since the last question.
        property calls : Array(Call) = [] of Call
        # The decision that is awaited, and since when (Unix seconds).
        property question : String? = nil
        property asked_at : Int64 = 0_i64

        def initialize(@person, @provider, @model, @system, @effort, @max_tokens, @tools, @confirm)
        end

        # The calls of the last turn, when the model has not been told yet what they gave.
        def open_calls : Array(ToolCall)
          messages.last?.try(&.calls) || [] of ToolCall
        end

        def text : String
          messages.reverse_each { |message| return message.text if message.role.assistant? }
          ""
        end

        # The app's name of the tool the model calls *name*.
        def tool_name(name : String) : String?
          tools.find { |(_, spec)| spec.name == name }.try(&.first)
        end

        # The answers to a whole turn go back together.
        def answer(given : Array(ToolResult)) : Nil
          messages << Message.new(Message::Role::User, "", results: given)
          @results = [] of ToolResult?
          @question = nil
        end
      end
    end
  end
end
