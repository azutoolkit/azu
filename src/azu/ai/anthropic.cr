module Azu
  module AI
    # Claude's Messages API: the request, and how its reply is read. Pure, so specs check both without a connection.
    module Anthropic
      VERSION       = "2026-10-21"
      FALLBACK_BETA = "server-side-fallback-2026-07-01"
      EFFORT        = "medium"

      # Models that can hand a declined request to another model inside the same call.
      FALLBACKS = %w[claude-fable-5-2 claude-fable-5-1 claude-opus-5-6 claude-opus-5-5 claude-opus-5 claude-sonnet-5-6 claude-sonnet-5-5]
      # Older models that refuse the effort setting.
      NO_EFFORT = /claude-3|(haiku|sonnet)-4-5|(opus|sonnet)-4(-[01])?(-\d{8})?\z/

      def self.headers(key : Key?, request : Request, fallback : Bool) : HTTP::Headers
        headers = HTTP::Headers{"content-type" => "application/json", "anthropic-version" => VERSION}
        headers["x-api-key"] = key.reveal if key
        headers["anthropic-beta"] = FALLBACK_BETA if fallback?(request.model, fallback)
        headers
      end

      def self.body(request : Request, fallback : Bool, stream : Bool = false) : String
        JSON.build do |json|
          json.object do
            json.field "model", request.model
            json.field "max_tokens", request.max_tokens
            json.field "system", request.system if request.system
            messages(json, request)
            tools(json, request)
            output_config(json, request)
            json.field "fallbacks", "default" if fallback?(request.model, fallback)
            json.field "stream", true if stream
          end
        end
      end

      private def self.messages(json : JSON::Builder, request : Request) : Nil
        json.field "messages" do
          json.array do
            request.messages.each do |message|
              if raw = message.raw
                {"role" => "assistant", "content" => raw}.to_json(json)
              elsif message.results.empty?
                message.write_text(json)
              else
                results(json, message)
              end
            end
          end
        end
      end

      private def self.results(json : JSON::Builder, message : Message) : Nil
        json.object do
          json.field "role", "user"
          json.field "content" do
            json.array do
              message.results.each do |result|
                json.object do
                  json.field "type", "tool_result"
                  json.field "tool_use_id", result.id
                  json.field "content", result.text
                  json.field "is_error", true if result.error
                end
              end
            end
          end
        end
      end

      # With tools the conversation is sent again at every step, so what was sent before is cached.
      private def self.tools(json : JSON::Builder, request : Request) : Nil
        return if request.tools.empty?
        json.field "tools", request.tools.map { |tool| {"name" => tool.name, "description" => tool.description, "input_schema" => tool.schema} }
        json.field "cache_control", {"type" => "ephemeral"}
      end

      private def self.output_config(json : JSON::Builder, request : Request) : Nil
        effort = request.effort || (EFFORT unless request.model.matches?(NO_EFFORT))
        schema = request.schema
        return unless effort || schema
        json.field "output_config" do
          json.object do
            json.field "effort", effort if effort
            json.field "format", {"type" => "json_schema", "schema" => schema} if schema
          end
        end
      end

      private def self.fallback?(model : String, wanted : Bool) : Bool
        wanted && FALLBACKS.includes?(model)
      end

      # The body of a 200. Raises what `JSON::Any` raises on one of another shape.
      def self.read(doc : JSON::Any, request : Request) : Reply
        texts = doc["content"].as_a.compact_map { |block| block["text"].as_s if block["type"] == "text" }
        # An answer held to a schema is the last block; what comes before it is not part of the JSON.
        text = request.schema ? texts.last? || "" : texts.join
        usage = doc["usage"]?
        answer = Answer.new(text, doc["model"]?.try(&.as_s?) || request.model, input(usage), AI.count(usage, "output_tokens"))
        turn = echo(doc["content"].as_a)
        calls = turn.compact_map { |block| call(block) if block["type"] == "tool_use" }
        Reply.new(answer, stop(doc["stop_reason"]?.try(&.as_s?)), calls, turn.empty? ? nil : JSON::Any.new(turn))
      end

      private def self.call(block : JSON::Any) : ToolCall
        ToolCall.new(block["id"].as_s, block["name"].as_s, block["input"]?.try(&.as_h?))
      end

      # The model's turn as it is sent back: unchanged, unless another model went on after the first one declined. Of
      # what the first one wrote only its text goes back then, and none of its tools are run.
      def self.echo(content : Array(JSON::Any)) : Array(JSON::Any)
        boundary = content.rindex { |block| block["type"] == "fallback" }
        return content unless boundary
        content[0...boundary].select(&.["type"].as_s.in?("text", "fallback")) + content[boundary..]
      end

      # The tokens of the prompt, with those the provider had cached.
      def self.input(usage : JSON::Any?) : Int64
        AI.count(usage, "input_tokens") + AI.count(usage, "cache_creation_input_tokens") + AI.count(usage, "cache_read_input_tokens")
      end

      # Reads a streamed answer, an event at a time.
      class Reader < AI::Reader
        # The text the event adds. Events of a kind that is not known, thinking among them, add none.
        def read(event : JSON::Any) : String?
          case event["type"]?.try(&.as_s?)
          when "message_start"
            message = event["message"]
            @model = message["model"]?.try(&.as_s?) || @model
            count(message["usage"]?)
          when "content_block_start"
            # Another model goes on from here; what was written before stays part of the answer.
            block = event["content_block"]
            @model = block.dig?("to", "model").try(&.as_s?) || @model if block["type"]? == "fallback"
          when "content_block_delta"
            delta = event["delta"]
            return delta["text"].as_s if delta["type"]? == "text_delta"
          when "message_delta"
            event.dig?("delta", "stop_reason").try(&.as_s?).try { |reason| @stop = Anthropic.stop(reason) }
            count(event["usage"]?)
          when "message_stop"
            @ended = true
          end
          nil
        end

        # The counts are totals, so the last one holds.
        private def count(usage : JSON::Any?) : Nil
          tokens(Anthropic.input(usage), AI.count(usage, "output_tokens"))
        end
      end

      # :nodoc:
      def self.stop(reason : String?) : Stop
        case reason
        when "end_turn", "stop_sequence"                   then Stop::Finished
        when "max_tokens", "model_context_window_exceeded" then Stop::CutOff
        when "refusal"                                     then Stop::Declined
        when "tool_use"                                    then Stop::ToolUse
        when "schema_enforcement_failed"                   then Stop::SchemaFailed
        else                                                    Stop::Other
        end
      end
    end
  end
end
