module Azu::MCP
  # What `mcp_tool` declares on an endpoint. A `nil` hint is left out of the definition, so the client assumes
  # the cautious default (a tool that is not read-only may be destructive).
  record ToolOptions,
    name : String? = nil,
    title : String? = nil,
    description : String? = nil,
    read_only : Bool? = nil,
    destructive : Bool? = nil,
    idempotent : Bool? = nil,
    open_world : Bool? = nil,
    confirm : Bool = false,
    arguments : Hash(String, String)? = nil,
    task : String? = nil

  # One tool: the route it calls and the definition `tools/list` gives for it.
  class Tool
    NAME = /\A[A-Za-z0-9_.\-]{1,128}\z/

    getter name : String
    getter method : Azu::Method
    # The route's full pattern, mount prefix included (`/api/users/:id`).
    getter path : String
    getter options : ToolOptions
    getter description : String
    getter input_schema : OpenAPI::Map
    getter output_schema : OpenAPI::Map?
    getter path_parameters : Array(String)
    # The argument names the agent uses, each with the field or path parameter of the route it fills.
    getter aliases : Hash(String, String)

    def initialize(
      @name : String,
      @method : Azu::Method,
      @path : String,
      @options : ToolOptions,
      @description : String,
      @input_schema : OpenAPI::Map,
      @output_schema : OpenAPI::Map?,
      @aliases : Hash(String, String) = {} of String => String,
    )
      raise ArgumentError.new("MCP tool name #{@name.inspect} must be 1-128 letters, digits, '_', '-' or '.'") unless @name.matches?(NAME)
      if (task = @options.task) && !TASK_SUPPORT.includes?(task)
        raise ArgumentError.new("MCP tool #{@name}: task must be true or :required, not #{task.inspect}")
      end
      @path_parameters = @path.scan(/\/[:*](\w+)/).map(&.[1])
    end

    # `execution.taskSupport` values a tool may declare (`mcp_tool task: true` is "optional").
    TASK_SUPPORT = %w[optional required]

    # Whether a call may run as an MCP task (`mcp_tool task: true` or `task: :required`).
    def task? : Bool
      !@options.task.nil?
    end

    # Whether a call must run as an MCP task (`mcp_tool task: :required`).
    def task_required? : Bool
      @options.task == "required"
    end

    # The names of the arguments the tool takes, as the agent writes them.
    def argument_names : Array(String)
      @input_schema["properties"]?.as?(OpenAPI::Map).try(&.keys) || [] of String
    end

    # The arguments as the route reads them: an aliased name becomes the field or path parameter it stands for.
    def route_arguments(arguments : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      arguments.each_with_object({} of String => JSON::Any) do |(name, value), routed|
        routed[@aliases[name]? || name] = value
      end
    end

    # Whether a person must allow each call (`mcp_tool confirm: true`).
    def confirm? : Bool
      @options.confirm
    end

    def read_only? : Bool
      read_only = @options.read_only
      read_only.nil? ? (@method.get? || @method.head?) : read_only
    end

    # The tool as `tools/list` describes it.
    def definition : OpenAPI::Map
      tool = OpenAPI::Map{"name" => @name, "description" => @description, "inputSchema" => @input_schema}
      @options.title.try { |title| tool["title"] = title }
      @output_schema.try { |schema| tool["outputSchema"] = schema }
      tool["annotations"] = annotations
      @options.task.try { |support| tool["execution"] = OpenAPI::Map{"taskSupport" => support} }
      tool
    end

    private def annotations : OpenAPI::Map
      hints = OpenAPI::Map{"readOnlyHint" => read_only?}
      @options.title.try { |title| hints["title"] = title }
      unless read_only?
        destructive = @options.destructive
        destructive = true if destructive.nil? && @method.delete?
        hints["destructiveHint"] = destructive unless destructive.nil?
        idempotent = @options.idempotent
        idempotent = true if idempotent.nil? && (@method.put? || @method.delete?)
        hints["idempotentHint"] = idempotent unless idempotent.nil?
      end
      @options.open_world.try { |open_world| hints["openWorldHint"] = open_world }
      hints
    end
  end
end
