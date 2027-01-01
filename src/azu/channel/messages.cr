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
    # and `ref` (optional, a string or a number) comes back on the `reply` so a client can match the two.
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
    # The handler is checked by the compiler: a routed channel with a `message` whose handler does not exist, or
    # takes another type, does not compile. A subclass answers its parent's messages and its own.
    module Messages
      # Handlers a message type cannot take by default: the channel's own callbacks.
      RESERVED_HANDLERS = %w[on_connect on_message on_binary on_ping on_pong on_close on_broadcast on_unknown]

      # The `ref` of the frame being handled, as JSON text (`7`, `"a"`), for `reply`. It is set only while the
      # handler runs: a fiber the handler spawns keeps its own copy and passes it to `reply_to`.
      getter message_ref : String? = nil

      # Declares that frames of *type* carry *contract* (an `Azu::Request`) and go to *to*, by default
      # `on_<type>` with every character that cannot be in a method name written as `_` (`"chat.say"` goes to
      # `on_chat_say`). A type whose default handler would be one of the channel's own callbacks (`"ping"`,
      # `"close"`, `"message"`, ...) needs a `to:`.
      macro message(type, contract, to = nil)
        {% type.raise "message takes the type as a string literal, such as \"say\"" unless type.is_a?(StringLiteral) %}
        {% handler = (to || "on_#{type.gsub(/[^a-zA-Z0-9_]/, "_").id}").id.stringify %}
        {% if to == nil && ::Azu::Channel::Messages::RESERVED_HANDLERS.includes?(handler) %}
          {% type.raise "message #{type} would go to #{handler.id}, one of the channel's own callbacks: name its handler with to:" %}
        {% end %}

        private def dispatch_message(type : String, payload : String) : Nil
          if type == {{ type }}
            if contract = message_contract({{ contract }}, payload)
              {{ handler.id }}(contract)
            end
            return
          end
          {% if @type.methods.any? { |method| method.name == "dispatch_message" } %}
            previous_def
          {% else %}
            super
          {% end %}
        end
      end

      def on_message(message : String)
        type, payload, @message_ref = Messages.read(message)
        return refuse("malformed", %(expected a JSON object with a "type")) unless type

        dispatch_message(type, payload)
      ensure
        @message_ref = nil
      end

      # A frame whose type no `message` declares; *payload* is its payload as JSON. Answers `unknown_type`.
      # Override to handle such frames another way.
      def on_unknown(type : String, payload : String) : Nil
        refuse("unknown_type", "no message of that type")
      end

      # Sends a frame of *type* carrying *payload* (anything with `to_json`), with *ref* (a string or a number)
      # when given.
      def push(type : String, payload = nil, *, ref : (String | Number)? = nil) : Nil
        send Messages.frame(type, payload, ref)
      end

      # `push` with the `ref` of the frame being handled: the answer to it.
      def reply(type : String, payload = nil) : Nil
        reply_to(message_ref, type, payload)
      end

      # `reply` to a frame whose `message_ref` was kept: for an answer sent after the handler has returned
      # (from a fiber it spawned), when `message_ref` is another frame's or nil.
      def reply_to(ref : String?, type : String, payload = nil) : Nil
        send Messages.build(type, payload, ref)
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
            json.field("ref") { json.raw(ref) } if ref
          end
        end)
      end

      # The text of a frame of *type*: what `push` sends, and what `broadcast` takes for a typed message.
      def self.frame(type : String, payload = nil, ref : (String | Number)? = nil) : String
        build(type, payload, ref.try(&.to_json))
      end

      # :nodoc:
      def self.build(type : String, payload, raw_ref : String?) : String
        JSON.build do |json|
          json.object do
            json.field "type", type
            json.field "payload", payload unless payload.nil?
            json.field("ref") { json.raw(raw_ref) } if raw_ref
          end
        end
      end

      # :nodoc:
      # The type, the payload and the ref of *text*, the last two as the JSON text the client sent: the contract
      # reads the payload itself, so a number keeps every digit. The type is nil for a frame that is not an
      # object with a string `type`.
      def self.read(text : String) : {String?, String, String?}
        type = ref = nil
        payload = "{}"
        pull = JSON::PullParser.new(text)
        pull.read_object do |key|
          case key
          when "type"    then pull.kind.string? ? (type = pull.read_string) : pull.skip
          when "payload" then pull.kind.null? ? pull.skip : (payload = pull.read_raw)
          when "ref"     then ref = Messages.read_ref(pull)
          else                pull.skip
          end
        end
        type = nil unless pull.kind.eof?
        {type, payload, ref}
      rescue JSON::Error # not JSON, or nested deeper than the standard library copies
        {nil, "{}", ref}
      end

      # :nodoc:
      # A `ref` is kept only when it is a string or a number.
      def self.read_ref(pull : JSON::PullParser) : String?
        kind = pull.kind
        return pull.read_raw if kind.string? || kind.int? || kind.float?
        pull.skip
        nil
      end

      # The last stop of the chain each `message` adds to: no declared type matched.
      private def dispatch_message(type : String, payload : String) : Nil
        on_unknown(type, payload)
      end

      # *payload* as a valid *contract*, or nil after refusing the frame.
      private def message_contract(contract : T.class, payload : String) : T? forall T
        message = begin
          contract.from_json(payload)
        rescue Exception # whatever a field's parser raises: only reading the payload runs here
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
    end
  end
end
