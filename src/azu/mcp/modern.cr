module Azu::MCP
  # Protocol 2026-07-28: no `initialize` and no session. Each request carries its `Envelope`, and each result says that
  # it is complete and which server gave it.
  class Server
    # Answers one message of the modern protocol with its HTTP status and body (`nil` for a notification).
    def handle_modern(message : Hash(String, JSON::Any), context : HTTP::Server::Context) : {Int32, OpenAPI::Map?}
      id = id_of(message["id"]?)
      unless message["jsonrpc"]? == "2.0" && (method = message["method"]?.try(&.as_s?))
        return {400, failure(id, INVALID_REQUEST, "Not a JSON-RPC 2.0 request")}
      end
      headers = context.request.headers
      unless message.has_key?("id")
        Envelope.check_notification(headers)
        return {202, nil}
      end
      return {400, failure(nil, INVALID_REQUEST, "A request's id is a string or an integer")} if id.nil?

      envelope = Envelope.read(message, method, headers)
      @on_client.try(&.call(envelope.client, context))
      params = message["params"]?.try(&.as_h?) || {} of String => JSON::Any
      dispatch_modern(id, method, params, context)
    rescue ex : Envelope::Refused
      {400, failure(id, ex.code, ex.message || "Refused", ex.data)}
    end

    private def dispatch_modern(id : OpenAPI::Value, method : String, params : Hash(String, JSON::Any),
                                context : HTTP::Server::Context) : {Int32, OpenAPI::Map?}
      case method
      when "server/discover" then {200, complete(success(id, cacheable(discovery)))}
      when "tools/list"      then {200, complete(success(id, cacheable(modern_tools)))}
      when "tools/call"      then {200, complete(call_modern(id, params, context))}
      else                        {404, failure(id, METHOD_NOT_FOUND, "Method not found: #{method}")}
      end
    end

    private def discovery : OpenAPI::Map
      result = OpenAPI::Map{
        "supportedVersions" => SUPPORTED_VERSIONS.map(&.as(OpenAPI::Value)),
        "capabilities"      => OpenAPI::Map{"tools" => OpenAPI::Map{"listChanged" => false}},
      }
      @instructions.try { |text| result["instructions"] = text }
      result
    end

    # The tools by name, so the list is the same text each time and a model's prompt cache holds.
    private def modern_tools : OpenAPI::Map
      tools = @catalog.tools.sort_by(&.name).map do |tool|
        definition = tool.definition
        definition.delete("execution") # tasks of the 2025-11-25 protocol
        definition.as(OpenAPI::Value)
      end
      OpenAPI::Map{"tools" => tools}
    end

    # `params.task` belongs to the 2025-11-25 protocol and is not read.
    private def call_modern(id : OpenAPI::Value, params : Hash(String, JSON::Any), context : HTTP::Server::Context) : OpenAPI::Map
      with_tool(id, params) do |tool, arguments|
        if tool.task_required? && @tasks
          next success(id, Result.error("#{tool.name} runs only as a task, which this server does not offer to clients of " \
                                        "protocol #{MODERN_VERSIONS.first} yet. Do not retry it."))
        end
        call_now(id, tool, arguments, context)
      end
    end

    # How long a client may keep the answer. Private: a cache shared by several people must not keep it.
    private def cacheable(result : OpenAPI::Map) : OpenAPI::Map
      result["ttlMs"] = @list_ttl.total_milliseconds.to_i64
      result["cacheScope"] = "private"
      result
    end

    private def complete(reply : OpenAPI::Map) : OpenAPI::Map
      if result = reply["result"]?.as?(OpenAPI::Map)
        result["resultType"] = "complete"
        meta = result["_meta"]?.as?(OpenAPI::Map) || OpenAPI::Map.new
        meta[Envelope::SERVER_INFO] = server_info
        result["_meta"] = meta
      end
      reply
    end
  end
end
