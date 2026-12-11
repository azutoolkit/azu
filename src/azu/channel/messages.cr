require "json"

module Azu
  abstract class Channel
    # Typed, validated messages for a channel: what `Azu::Request` contracts are to an endpoint.
    #
    # ```
    # class ChatChannel < Azu::Channel
    #   include Azu::Channel::Messages
    #
    #   struct Say
    #     include Azu::Request
    #     getter text : String
    #     validate text, presence: true
    #   end
    #
    #   message "say", Say # calls on_say(message : Say)
    #
    #   def on_say(message : Say)
    #     reply "said", {text: message.text}
    #   end
    #
    #   # on_connect, on_binary, on_ping, on_pong and on_close as in any channel
    # end
    # ```
    #
    # The module defines `on_message`. A text frame is one JSON object, `{"type": "say", "payload": {...}, "ref": 7}`:
    # `type` picks the contract, `payload` (an empty object when left out) is read as that contract and validated,
    # and `ref` (optional, a string or a number) comes back on the answer so a client can match the two.
    #
    # A frame that cannot be handled is answered with an error frame and the connection stays open:
    #
    # ```text
    # {"type":"error","code":"validation_failed","message":"...","errors":{"text":["..."]},"ref":7}
    # ```
    #
    # | `code` | When |
    # |---|---|
    # | `malformed` | Not a JSON object, or without a `type` that is a string |
    # | `unknown_type` | No `message` declares the type (see `on_unknown`) |
    # | `invalid_payload` | The payload cannot be read as the contract (a field is missing or of another type) |
    # | `validation_failed` | A `validate` rule of the contract failed; `errors` lists the messages by field |
    #
    # The handler is checked by the compiler: a `message` whose handler does not exist, or takes another type,
    # does not compile. Include the module in the class that declares the messages.
    module Messages
      # The `ref` of the frame being handled, for `reply`.
      getter message_ref : JSON::Any? = nil

      macro included
        # :nodoc:
        MESSAGE_CONTRACTS = {} of String => Nil

        macro finished
          private def dispatch_message(type : String, payload : String) : Nil
            \{% for type, entry in MESSAGE_CONTRACTS %}
              if type == \{{ type }}
                if contract = message_contract(\{{ entry[0] }}, payload)
                  \{{ entry[1].id }}(contract)
                end
                return
              end
            \{% end %}
            on_unknown(type, payload)
          end
        end
      end

      # Declares that frames of *type* carry *contract* (an `Azu::Request`) and go to *to*, by default
      # `on_<type>` with every character that cannot be in a method name written as `_` (`"chat.say"` goes to
      # `on_chat_say`).
      macro message(type, contract, to = nil)
        {% type.raise "message takes the type as a string literal, such as \"say\"" unless type.is_a?(StringLiteral) %}
        {% type.raise "message #{type} is declared twice" if MESSAGE_CONTRACTS[type] %}
        {% MESSAGE_CONTRACTS[type] = {contract, to || "on_#{type.gsub(/[^a-zA-Z0-9_]/, "_").id}"} %}
      end

      def on_message(message : String)
        frame = begin
          JSON.parse(message).as_h?
        rescue JSON::ParseException
          nil
        end
        @message_ref = reference(frame.try(&.["ref"]?))
        type = frame.try(&.["type"]?).try(&.as_s?)
        return refuse("malformed", %(expected a JSON object with a "type")) if frame.nil? || type.nil?

        dispatch_message(type, (frame["payload"]? || JSON::Any.new({} of String => JSON::Any)).to_json)
      ensure
        @message_ref = nil
      end

      # A frame whose type no `message` declares; *payload* is its payload as JSON. Answers `unknown_type`.
      # Override to handle such frames another way.
      def on_unknown(type : String, payload : String) : Nil
        refuse("unknown_type", "no message of that type")
      end

      # Sends a frame of *type* carrying *payload* (anything with `to_json`), with *ref* when given.
      def push(type : String, payload = nil, *, ref : JSON::Any? = nil) : Nil
        send Messages.frame(type, payload, ref)
      end

      # `push` with the `ref` of the frame being handled: the answer to it.
      def reply(type : String, payload = nil) : Nil
        push(type, payload, ref: message_ref)
      end

      # Answers the frame being handled with an error frame; the connection stays open.
      def refuse(code : String, message : String, errors : Hash(String, Array(String))? = nil) : Nil
        ref = message_ref
        send(JSON.build do |json|
          json.object do
            json.field "type", "error"
            json.field "code", code
            json.field "message", message
            json.field "errors", errors if errors
            json.field "ref", ref if ref
          end
        end)
      end

      # The text of a frame of *type*: what `push` sends, and what `broadcast` takes for a typed message.
      def self.frame(type : String, payload = nil, ref : JSON::Any? = nil) : String
        JSON.build do |json|
          json.object do
            json.field "type", type
            json.field "payload", payload unless payload.nil?
            json.field "ref", ref if ref
          end
        end
      end

      # *payload* as a valid *contract*, or nil after refusing the frame.
      private def message_contract(contract : T.class, payload : String) : T? forall T
        message = begin
          contract.from_json(payload)
        rescue JSON::Error | ArgumentError | Time::Format::Error
          refuse("invalid_payload", "the payload cannot be read as this message")
          return
        end
        errors = message.errors
        return message if errors.empty?

        fields = Hash(String, Array(String)).new
        errors.each { |error| (fields[error.field.to_s] ||= [] of String) << error.message }
        refuse("validation_failed", "the message is not valid", fields)
        nil
      end

      # A `ref` is echoed only when it is a string or a number: nothing a client could make large by nesting.
      private def reference(ref : JSON::Any?) : JSON::Any?
        return unless ref
        ref if ref.as_s? || ref.as_i64? || ref.as_f?
      end
    end
  end
end
