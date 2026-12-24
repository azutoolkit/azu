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
            json.field "messages", request.messages
            output_config(json, request)
            json.field "fallbacks", "default" if fallback?(request.model, fallback)
            json.field "stream", true if stream
          end
        end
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
        answer = Answer.new(text, doc["model"]?.try(&.as_s?) || request.model, AI.count(usage, "input_tokens"), AI.count(usage, "output_tokens"))
        Reply.new(answer, stop(doc["stop_reason"]?.try(&.as_s?)))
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
          tokens(AI.count(usage, "input_tokens"), AI.count(usage, "output_tokens"))
        end
      end

      # :nodoc:
      def self.stop(reason : String?) : Stop
        case reason
        when "end_turn", "stop_sequence"                   then Stop::Finished
        when "max_tokens", "model_context_window_exceeded" then Stop::CutOff
        when "refusal"                                     then Stop::Declined
        when "schema_enforcement_failed"                   then Stop::SchemaFailed
        else                                                    Stop::Other
        end
      end
    end
  end
end
