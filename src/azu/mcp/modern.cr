module Azu::MCP
  # Protocol 2026-07-28: no `initialize` and no session. Each request carries its `Envelope`, and each result says what
  # kind it is and which server gave it.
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
      dispatch_modern(id, method, params, envelope, context)
    rescue ex : TaskError
      {200, failure(id, ex.code, ex.message || "Task error")}
    rescue ex : Envelope::Refused
      {400, failure(id, ex.code, ex.message || "Refused", ex.data)}
    end

    private def dispatch_modern(id : OpenAPI::Value, method : String, params : Hash(String, JSON::Any), envelope : Envelope,
                                context : HTTP::Server::Context) : {Int32, OpenAPI::Map?}
      case method
      when "server/discover" then {200, complete(success(id, cacheable(discovery)))}
      when "tools/list"      then {200, complete(success(id, cacheable(modern_tools)))}
      when "tools/call"      then {200, complete(call_modern(id, params, envelope, context))}
      when "tasks/get", "tasks/update", "tasks/cancel"
        return unknown_method(id, method) unless tasks = extension_tasks
        needs_tasks! unless envelope.tasks?
        {200, complete(success(id, tasks.handle_extension(method, params, context, @task_settings)))}
      else
        unknown_method(id, method)
      end
    end

    private def unknown_method(id : OpenAPI::Value, method : String) : {Int32, OpenAPI::Map?}
      {404, failure(id, METHOD_NOT_FOUND, "Method not found: #{method}")}
    end

    private def needs_tasks! : NoReturn
      Envelope.missing_capability!(OpenAPI::Map{"extensions" => OpenAPI::Map{Envelope::TASKS => OpenAPI::Map.new}})
    end

    private def discovery : OpenAPI::Map
      capabilities = OpenAPI::Map{"tools" => OpenAPI::Map{"listChanged" => false}}
      capabilities["extensions"] = OpenAPI::Map{Envelope::TASKS => OpenAPI::Map.new} if extension_tasks
      result = OpenAPI::Map{
        "supportedVersions" => SUPPORTED_VERSIONS.map(&.as(OpenAPI::Value)),
        "capabilities"      => capabilities,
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

    # The server decides what runs as a task: a tool declared `task:`, for a client that understands tasks. `params.task`
    # belongs to the 2025-11-25 protocol and is not read.
    private def call_modern(id : OpenAPI::Value, params : Hash(String, JSON::Any), envelope : Envelope,
                            context : HTTP::Server::Context) : OpenAPI::Map
      with_tool(id, params) do |tool, arguments|
        if tasks = task_backend(tool, envelope, context)
          next success(id, tasks.start_extension(tool, arguments, context, @task_settings))
        end
        if tool.task_required? && @tasks
          next success(id, Result.error("#{tool.name} runs only as a task, which this server does not offer to clients of " \
                                        "protocol #{MODERN_VERSIONS.first}. Do not retry it."))
        end
        if confirm = client_confirm_for(tool)
          next success(id, confirmed_call(confirm, tool, arguments, params, envelope, context))
        end
        call_now(id, tool, arguments, context)
      end
    end

    private def extension_tasks : TaskBackend?
      @tasks.try { |tasks| tasks if tasks.extension? }
    end

    # What runs this call as a task, nil when it runs at once: a task has an owner, so a caller who is not signed in
    # gets one only for a tool that has no other way to run (and is told to sign in).
    private def task_backend(tool : Tool, envelope : Envelope, context : HTTP::Server::Context) : TaskBackend?
      return unless (tasks = extension_tasks) && tool.task?
      needs_tasks! if tool.task_required? && !envelope.tasks?
      tasks if envelope.tasks? && (tool.task_required? || context.principal?)
    end

    # Not for a tool whose task waits for a person in the app: a client that says nothing of tasks would otherwise answer
    # for that person.
    private def client_confirm_for(tool : Tool) : ClientConfirm?
      @client_confirm if tool.confirm? && !(tool.task? && @tasks)
    end

    # A `confirm: true` call whose person is asked in the client.
    private def confirmed_call(confirm : ClientConfirm, tool : Tool, arguments : Hash(String, JSON::Any),
                               params : Hash(String, JSON::Any), envelope : Envelope, context : HTTP::Server::Context) : OpenAPI::Map
      Envelope.missing_capability!(OpenAPI::Map{"elicitation" => OpenAPI::Map.new}) unless envelope.forms?
      principal = context.principal?
      state = params["requestState"]?
      answer = confirm.answer(state, params["inputResponses"]?, tool, arguments, principal) if state
      case answer
      when true  then Invocation.call(@app, tool, arguments, context)
      when false then Result.error("The person did not allow #{tool.name}. Do not retry it.")
      else            confirm.ask(tool, arguments, principal)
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
        result["resultType"] = "complete" unless result.has_key?("resultType")
        meta = result["_meta"]?.as?(OpenAPI::Map) || OpenAPI::Map.new
        meta[Envelope::SERVER_INFO] = server_info
        result["_meta"] = meta
      end
      reply
    end
  end
end
