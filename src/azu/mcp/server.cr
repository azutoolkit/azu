module Azu::MCP
  # Who the server is, as `initialize` tells the client.
  record Info, name : String, version : String, title : String? = nil

  # Decides whether a call to a `confirm: true` tool may run. Without one such a call is refused with a message
  # that asks the agent to have a person do it.
  alias Approval = Proc(Tool, Hash(String, JSON::Any), HTTP::Server::Context, Bool)

  # The client that sent `initialize`, as its `clientInfo` names it (`claude-code`, `2.1.0`).
  record Client, name : String?, version : String?

  # Called on every `initialize`, with the client and the request: to record which program an agent uses.
  alias OnInitialize = Proc(Client, HTTP::Server::Context, Nil)

  # The JSON-RPC side of the server: one message in, one response out (`nil` for a notification). Stateless: no
  # session is kept between requests, so any node of a cluster can answer any of them.
  class Server
    # JSON-RPC error codes.
    PARSE_ERROR      = -32700
    INVALID_REQUEST  = -32600
    METHOD_NOT_FOUND = -32601
    INVALID_PARAMS   = -32602

    getter catalog : Catalog

    def initialize(@app : App, @info : Info, @catalog : Catalog, @instructions : String? = nil, @approval : Approval? = nil,
                   @on_initialize : OnInitialize? = nil)
    end

    def handle(message : JSON::Any, context : HTTP::Server::Context) : OpenAPI::Map?
      return failure(nil, INVALID_REQUEST, "Batches are not supported: send one message per request") if message.as_a?
      unless (object = message.as_h?) && object["jsonrpc"]? == "2.0" && (method = object["method"]?.try(&.as_s?))
        return failure(id_of(message), INVALID_REQUEST, "Not a JSON-RPC 2.0 request")
      end
      return unless object.has_key?("id") # a notification (`notifications/initialized`, `notifications/cancelled`) is not answered

      id = id_of(message)
      params = object["params"]?.try(&.as_h?) || {} of String => JSON::Any
      dispatch(id, method, params, context)
    end

    private def dispatch(id : OpenAPI::Value, method : String, params : Hash(String, JSON::Any), context : HTTP::Server::Context) : OpenAPI::Map
      case method
      when "initialize"
        announce(params, context)
        success(id, initialize_result(params))
      when "ping"       then success(id, OpenAPI::Map.new)
      when "tools/list" then success(id, OpenAPI::Map{"tools" => @catalog.tools.map(&.definition.as(OpenAPI::Value))})
      when "tools/call" then call_tool(id, params, context)
      else                   failure(id, METHOD_NOT_FOUND, "Method not found: #{method}")
      end
    end

    private def announce(params : Hash(String, JSON::Any), context : HTTP::Server::Context) : Nil
      return unless hook = @on_initialize
      info = params["clientInfo"]?.try(&.as_h?)
      hook.call(Client.new(info.try(&.["name"]?).try(&.as_s?), info.try(&.["version"]?).try(&.as_s?)), context)
    end

    private def initialize_result(params : Hash(String, JSON::Any)) : OpenAPI::Map
      asked = params["protocolVersion"]?.try(&.as_s?)
      version = asked && PROTOCOL_VERSIONS.includes?(asked) ? asked : PROTOCOL_VERSIONS.first
      server = OpenAPI::Map{"name" => @info.name, "version" => @info.version}
      @info.title.try { |title| server["title"] = title }
      result = OpenAPI::Map{
        "protocolVersion" => version,
        "capabilities"    => OpenAPI::Map{"tools" => OpenAPI::Map{"listChanged" => false}},
        "serverInfo"      => server,
      }
      @instructions.try { |text| result["instructions"] = text }
      result
    end

    private def call_tool(id : OpenAPI::Value, params : Hash(String, JSON::Any), context : HTTP::Server::Context) : OpenAPI::Map
      name = params["name"]?.try(&.as_s?)
      return failure(id, INVALID_PARAMS, "tools/call needs the tool's name") unless name
      return failure(id, INVALID_PARAMS, "Unknown tool: #{name}") unless tool = @catalog[name]?
      raw = params["arguments"]?
      arguments = raw.nil? || raw.raw.nil? ? {} of String => JSON::Any : raw.as_h?
      return failure(id, INVALID_PARAMS, "The arguments of #{name} must be an object") unless arguments

      if tool.confirm? && !approved?(tool, arguments, context)
        return success(id, Result.error("#{tool.name} needs a person's approval before it runs, and none was given. " \
                                        "Do not retry it: ask the user to approve or run it themselves."))
      end
      success(id, Invocation.call(@app, tool, arguments, context))
    end

    private def approved?(tool : Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context) : Bool
      @approval.try(&.call(tool, arguments, context)) || false
    end

    private def id_of(message : JSON::Any) : OpenAPI::Value
      raw = message.as_h?.try(&.["id"]?).try(&.raw)
      raw if raw.is_a?(String) || raw.is_a?(Int64)
    end

    private def success(id : OpenAPI::Value, result : OpenAPI::Map) : OpenAPI::Map
      OpenAPI::Map{"jsonrpc" => "2.0", "id" => id, "result" => result}
    end

    def failure(id : OpenAPI::Value, code : Int32, message : String) : OpenAPI::Map
      OpenAPI::Map{"jsonrpc" => "2.0", "id" => id, "error" => OpenAPI::Map{"code" => code.to_i64, "message" => message}}
    end
  end
end
