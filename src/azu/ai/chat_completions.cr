module Azu
  module AI
    # Chat Completions, as OpenAI, Gemini, Grok and servers such as Ollama and vLLM accept it: the request, and how its
    # reply is read. Pure, so specs check both without a connection.
    module ChatCompletions
      def self.headers(key : Key?) : HTTP::Headers
        headers = HTTP::Headers{"content-type" => "application/json"}
        headers["authorization"] = "Bearer #{key.reveal}" if key
        headers
      end

      def self.body(request : Request, provider : Provider) : String
        JSON.build do |json|
          json.object do
            json.field "model", request.model
            # OpenAI's reasoning models refuse the older name; other servers may know only that one.
            json.field provider.open_ai? ? "max_completion_tokens" : "max_tokens", request.max_tokens
            json.field "reasoning_effort", request.effort if request.effort
            json.field "messages" do
              json.array do
                if system = request.system
                  {"role" => "system", "content" => system}.to_json(json)
                end
                request.messages.each(&.to_json(json))
              end
            end
            response_format(json, request)
          end
        end
      end

      private def self.response_format(json : JSON::Builder, request : Request) : Nil
        return unless schema = request.schema
        json.field "response_format" do
          json.object do
            json.field "type", "json_schema"
            json.field "json_schema", {"name" => request.schema_name || "answer", "strict" => true, "schema" => schema}
          end
        end
      end

      # The body of a 200. Raises what `JSON::Any` raises on one of another shape.
      def self.read(doc : JSON::Any, request : Request) : Reply
        choice = doc["choices"].as_a.first
        message = choice["message"]
        usage = doc["usage"]?
        answer = Answer.new(message["content"]?.try(&.as_s?) || "", doc["model"]?.try(&.as_s?) || request.model,
          AI.count(usage, "prompt_tokens"), AI.count(usage, "completion_tokens"))
        refused = message["refusal"]?.try(&.as_s?).presence
        Reply.new(answer, refused ? Stop::Declined : stop(choice["finish_reason"]?.try(&.as_s?)))
      end

      private def self.stop(reason : String?) : Stop
        case reason
        when "stop"           then Stop::Finished
        when "length"         then Stop::CutOff
        when "content_filter" then Stop::Declined
        else                       Stop::Other
        end
      end
    end
  end
end
