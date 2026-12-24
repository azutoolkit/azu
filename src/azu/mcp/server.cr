module Azu::MCP
  # Who the server is, as `initialize` tells the client.
  record Info, name : String, version : String, title : String? = nil

  # Decides whether a call to a `confirm: true` tool may run. Without one such a call is refused with a message
  # that asks the agent to have a person do it.
  alias Approval = Proc(Tool, Hash(String, JSON::Any), HTTP::Server::Context, Bool)

  # The client, as its `clientInfo` names it (`claude-code`, `2.1.0`). It says so itself: fit for a log or a page,
  # not for deciding what it may do.
  record Client, name : String?, version : String? do
    def self.from(info : JSON::Any?) : self
      fields = info.try(&.as_h?)
      new(fields.try(&.["name"]?).try(&.as_s?), fields.try(&.["version"]?).try(&.as_s?))
    end
  end

  # Called on every `initialize`, with the client and the request: to record which program an agent uses.
  alias OnInitialize = Proc(Client, HTTP::Server::Context, Nil)

  # Called on every request of protocol 2026-07-28 or later, which has no `initialize`, with the client and the request.
  alias OnClient = Proc(Client, HTTP::Server::Context, Nil)

  # How tasks answer: the `pollInterval` they suggest and how long `tasks/result` waits for a task to finish.
  record TaskSettings, poll_interval : Time::Span = 2.seconds, wait : Time::Span = 30.seconds

  # A task method's answer that is a JSON-RPC error.
  class TaskError < Exception
    getter code : Int32

    def initialize(@code : Int32, message : String)
      super(message)
    end
  end

  # What runs MCP tasks (`require "azu/mcp/tasks"` sets `MCP.tasks` to azu/runs' one). Without one the server
  # declares no `tasks` capability and a task-augmented call is answered as the spec says.
  abstract class TaskBackend
    # Called by the handler that serves `app`: the app whose router the tasks' calls go to.
    def attach(app : App) : Nil
    end

    # Starts the call of `tool` as a task and answers the `CreateTaskResult`.
    abstract def start(tool : Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context,
                       settings : TaskSettings) : OpenAPI::Map

    # Answers `tasks/get`, `tasks/result`, `tasks/cancel` and `tasks/list`; raises `TaskError`.
    abstract def handle(method : String, params : Hash(String, JSON::Any), context : HTTP::Server::Context,
                        settings : TaskSettings) : OpenAPI::Map

    # Whether the backend also runs tasks of the extension (protocol 2026-07-28), with the two methods below. One that
    # does not serves the earlier protocol only: for newer clients the server then has no tasks.
    def extension? : Bool
      false
    end

    # `start` for the extension: the task's own fields, with `resultType: "task"`.
    def start_extension(tool : Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context,
                        settings : TaskSettings) : OpenAPI::Map
      raise TaskError.new(Server::INTERNAL_ERROR, "#{self.class.name} runs no tasks of the extension")
    end

    # `handle` for the extension: `tasks/get`, `tasks/update` and `tasks/cancel`.
    def handle_extension(method : String, params : Hash(String, JSON::Any), context : HTTP::Server::Context,
                         settings : TaskSettings) : OpenAPI::Map
      raise TaskError.new(Server::INTERNAL_ERROR, "#{self.class.name} runs no tasks of the extension")
    end
  end

  # The JSON-RPC side of the server: one message in, one response out (`nil` for a notification). Stateless: no
  # session is kept between requests, so any node of a cluster can answer any of them.
  class Server
    # JSON-RPC error codes.
    PARSE_ERROR      = -32700
    INVALID_REQUEST  = -32600
    METHOD_NOT_FOUND = -32601
    INVALID_PARAMS   = -32602
    INTERNAL_ERROR   = -32603

    TASK_METHODS = %w[tasks/get tasks/result tasks/cancel tasks/list]

    getter catalog : Catalog

    def initialize(@app : App, @info : Info, @catalog : Catalog, @instructions : String? = nil, @approval : Approval? = nil,
                   @on_initialize : OnInitialize? = nil, @tasks : TaskBackend? = MCP.tasks,
                   @task_settings : TaskSettings = TaskSettings.new, @on_client : OnClient? = nil,
                   @list_ttl : Time::Span = 5.minutes, @client_confirm : ClientConfirm? = nil)
      if @approval && @client_confirm
        raise ArgumentError.new("Give approval or client_confirm, not both: the client's answer never replaces the app's approval")
      end
    end

    def handle(message : JSON::Any, context : HTTP::Server::Context) : OpenAPI::Map?
      return failure(nil, INVALID_REQUEST, "Batches are not supported: send one message per request") if message.as_a?
      unless (object = message.as_h?) && object["jsonrpc"]? == "2.0" && (method = object["method"]?.try(&.as_s?))
        return failure(id_of(message.as_h?.try(&.["id"]?)), INVALID_REQUEST, "Not a JSON-RPC 2.0 request")
      end
      return unless object.has_key?("id") # a notification (`notifications/initialized`, `notifications/cancelled`) is not answered

      id = id_of(object["id"]?)
      params = object["params"]?.try(&.as_h?) || {} of String => JSON::Any
      dispatch(id, method, params, context)
    end

    private def dispatch(id : OpenAPI::Value, method : String, params : Hash(String, JSON::Any), context : HTTP::Server::Context) : OpenAPI::Map
      case method
      when "initialize"
        announce(params, context)
        success(id, initialize_result(params))
      when "ping"       then success(id, OpenAPI::Map.new)
      when "tools/list" then success(id, OpenAPI::Map{"tools" => @catalog.tools.map { |tool| listed(tool).as(OpenAPI::Value) }})
      when "tools/call" then call_tool(id, params, context)
      when .in?(TASK_METHODS)
        task_method(id, method, params, context)
      else failure(id, METHOD_NOT_FOUND, "Method not found: #{method}")
      end
    end

    private def task_method(id : OpenAPI::Value, method : String, params : Hash(String, JSON::Any), context : HTTP::Server::Context) : OpenAPI::Map
      tasks = @tasks || return failure(id, METHOD_NOT_FOUND, "Method not found: #{method} (this server runs no tasks)")
      success(id, tasks.handle(method, params, context, @task_settings))
    rescue ex : TaskError
      failure(id, ex.code, ex.message || "Task error")
    end

    private def announce(params : Hash(String, JSON::Any), context : HTTP::Server::Context) : Nil
      return unless hook = @on_initialize
      hook.call(Client.from(params["clientInfo"]?), context)
    end

    private def initialize_result(params : Hash(String, JSON::Any)) : OpenAPI::Map
      asked = params["protocolVersion"]?.try(&.as_s?)
      version = asked && PROTOCOL_VERSIONS.includes?(asked) ? asked : PROTOCOL_VERSIONS.first
      result = OpenAPI::Map{
        "protocolVersion" => version,
        "capabilities"    => capabilities,
        "serverInfo"      => server_info,
      }
      @instructions.try { |text| result["instructions"] = text }
      result
    end

    private def server_info : OpenAPI::Map
      server = OpenAPI::Map{"name" => @info.name, "version" => @info.version}
      @info.title.try { |title| server["title"] = title }
      server
    end

    # A tool's definition; without tasks, the server says nothing about them (`execution` is left out).
    private def listed(tool : Tool) : OpenAPI::Map
      definition = tool.definition
      definition.delete("execution") unless @tasks
      definition
    end

    private def capabilities : OpenAPI::Map
      capabilities = OpenAPI::Map{"tools" => OpenAPI::Map{"listChanged" => false}}
      if @tasks
        call = OpenAPI::Map{"call" => OpenAPI::Map.new}
        capabilities["tasks"] = OpenAPI::Map{
          "list"     => OpenAPI::Map.new,
          "cancel"   => OpenAPI::Map.new,
          "requests" => OpenAPI::Map{"tools" => call},
        }
      end
      capabilities
    end

    private def call_tool(id : OpenAPI::Value, params : Hash(String, JSON::Any), context : HTTP::Server::Context) : OpenAPI::Map
      with_tool(id, params) do |tool, arguments|
        next task_call(id, tool, arguments, context) if params.has_key?("task")
        call_now(id, tool, arguments, context)
      end
    end

    # The tool a `tools/call` names and its arguments, or the error that says what is wrong with them.
    private def with_tool(id : OpenAPI::Value, params : Hash(String, JSON::Any), & : Tool, Hash(String, JSON::Any) -> OpenAPI::Map) : OpenAPI::Map
      name = params["name"]?.try(&.as_s?)
      return failure(id, INVALID_PARAMS, "tools/call needs the tool's name") unless name
      return failure(id, INVALID_PARAMS, "Unknown tool: #{name}") unless tool = @catalog[name]?
      raw = params["arguments"]?
      arguments = raw.nil? || raw.raw.nil? ? {} of String => JSON::Any : raw.as_h?
      return failure(id, INVALID_PARAMS, "The arguments of #{name} must be an object") unless arguments

      yield tool, arguments
    end

    # A `tools/call` answered when the tool has run.
    private def call_now(id : OpenAPI::Value, tool : Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context) : OpenAPI::Map
      if tool.task_required? && @tasks
        return failure(id, METHOD_NOT_FOUND, "#{tool.name} runs only as a task: call it with params.task")
      end
      if tool.confirm? && !approved?(tool, arguments, context)
        return success(id, Result.error("#{tool.name} needs a person's approval before it runs, and none was given. " \
                                        "Do not retry it: ask the user to approve or run it themselves."))
      end
      success(id, Invocation.call(@app, tool, arguments, context))
    end

    # A task-augmented `tools/call`: answered at once with the task, run by a worker.
    private def task_call(id : OpenAPI::Value, tool : Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context) : OpenAPI::Map
      tasks = @tasks
      unless tasks && tool.task?
        return failure(id, METHOD_NOT_FOUND, "#{tool.name} does not run as a task: call it without params.task")
      end
      success(id, tasks.start(tool, arguments, context, @task_settings))
    rescue ex : TaskError
      failure(id, ex.code, ex.message || "Task error")
    end

    private def approved?(tool : Tool, arguments : Hash(String, JSON::Any), context : HTTP::Server::Context) : Bool
      @approval.try(&.call(tool, arguments, context)) || false
    end

    private def id_of(id : JSON::Any?) : OpenAPI::Value
      raw = id.try(&.raw)
      raw if raw.is_a?(String) || raw.is_a?(Int64)
    end

    private def success(id : OpenAPI::Value, result : OpenAPI::Map) : OpenAPI::Map
      OpenAPI::Map{"jsonrpc" => "2.0", "id" => id, "result" => result}
    end

    def failure(id : OpenAPI::Value, code : Int32, message : String, data : OpenAPI::Map? = nil) : OpenAPI::Map
      error = OpenAPI::Map{"code" => code.to_i64, "message" => message}
      error["data"] = data if data
      OpenAPI::Map{"jsonrpc" => "2.0", "id" => id, "error" => error}
    end
  end
end
