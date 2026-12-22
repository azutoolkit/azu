module Azu::MCP
  # The tools of an app: every route whose endpoint declares `mcp_tool`, mounted apps included. Built from the
  # same contracts as the OpenAPI document, so a tool's arguments are the endpoint's request fields with their
  # `validate` rules as JSON Schema keywords, and its output schema is the response's.
  #
  # A route no agent may call is not a tool: one declared `humans_only!`, and under `c.auth.agents = :opt_in` one
  # that does not opt in (`agents_allowed!` or `require_delegation`).
  class Catalog
    NO_BODY = {Azu::Method::Get, Azu::Method::Delete, Azu::Method::Head, Azu::Method::Options, Azu::Method::Trace}

    getter tools : Array(Tool)
    @by_name : Hash(String, Tool)

    def initialize(app : App)
      @tools = [] of Tool
      @names = Set(String).new
      @mounts_seen = Set(UInt64).new
      @opt_in = app.config.auth.agents_opt_in?
      collect(app.router)
      @by_name = @tools.to_h { |tool| {tool.name, tool} }
    end

    def []?(name : String) : Tool?
      @by_name[name]?
    end

    def empty? : Bool
      @tools.empty?
    end

    private def collect(router : Router) : Nil
      router.registered_routes.each do |route|
        if mount = route.target.mount
          next if route.path.ends_with?("/*mount_path")
          collect(mount.child.router) if @mounts_seen.add?(mount.object_id)
          next
        end
        next if route.method.web_socket? || route.method.connect? || route.auto_head? || route.method.head?
        next unless options = MCP.declared(route.target.endpoint_class_name)
        next unless open_to_agents?(route)
        add(route, router.mount_prefix, options)
      end
    end

    private def open_to_agents?(route : Router::Route) : Bool
      return true if route.public?
      requirement = route.requires
      return false if requirement.try(&.agents) == :forbidden
      return true unless @opt_in
      !requirement.nil? && (requirement.agents == :allowed || !requirement.delegation.nil?)
    end

    private def add(route : Router::Route, prefix : String, options : ToolOptions) : Nil
      operation = route.target.openapi_operation
      path = route.path == "/" && !prefix.empty? ? prefix : prefix + route.path
      name = unique(options.name || default_name(route.target.endpoint_class_name))
      input, output = schemas(operation, route.method, path)
      aliases = options.arguments || {} of String => String
      rename(input, aliases, name)
      @tools << Tool.new(name, route.method, path, options, describe(route, options, path), input, output, aliases)
    end

    # `Users::CreateEndpoint` is `users_create`, as its conventional action name.
    private def default_name(type_name : String) : String
      Endpoint.derive_action_name(type_name).gsub('.', '_')
    end

    private def unique(name : String) : String
      candidate = name
      suffix = 1
      until @names.add?(candidate)
        suffix += 1
        candidate = "#{name}_#{suffix}"
      end
      candidate
    end

    private def describe(route : Router::Route, options : ToolOptions, path : String) : String
      text = options.description || route.description || route.summary || "#{route.method.to_s.upcase} #{path}"
      options.confirm ? "#{text} Each call needs a person's approval." : text
    end

    private def schemas(operation : OpenAPI::Operation?, method : Azu::Method, path : String) : {OpenAPI::Map, OpenAPI::Map?}
      return {path_only(path), nil} unless operation
      fields = NO_BODY.includes?(method) ? operation.form_schema : operation.request_schema
      input = fields ? OpenAPI.standalone(fields, operation.components) : OpenAPI::Map{"type" => "object", "properties" => OpenAPI::Map.new}
      require_path_parameters(input, path)
      input["additionalProperties"] = false
      output = operation.response_schema.try { |schema| OpenAPI.standalone(schema, operation.components) }
      output = nil unless output.try(&.["type"]?) == "object"
      {input, output}
    end

    # `mcp_tool arguments: {"review" => "number"}`: the agent writes `review` for the route's `number`.
    private def rename(input : OpenAPI::Map, aliases : Hash(String, String), tool : String) : Nil
      return if aliases.empty?
      properties = input["properties"].as(OpenAPI::Map)
      required = input["required"]?.as?(Array(OpenAPI::Value))
      aliases.each do |argument, field|
        unless schema = properties.delete(field)
          raise ArgumentError.new("MCP tool #{tool}: `arguments` renames #{field.inspect}, which is neither a field of the request nor a path parameter")
        end
        raise ArgumentError.new("MCP tool #{tool}: `arguments` renames #{field.inspect} to #{argument.inspect}, which is taken") if properties.has_key?(argument)
        properties[argument] = schema
        required.try { |list| list.map! { |name| name == field ? argument.as(OpenAPI::Value) : name } }
      end
    end

    private def path_only(path : String) : OpenAPI::Map
      input = OpenAPI::Map{"type" => "object", "properties" => OpenAPI::Map.new, "additionalProperties" => false}
      require_path_parameters(input, path)
      input
    end

    # The path's parameters are arguments too, always required: the route cannot be called without them.
    private def require_path_parameters(input : OpenAPI::Map, path : String) : Nil
      names = path.scan(/\/[:*](\w+)/).map(&.[1])
      return if names.empty?
      properties = (input["properties"]?.as?(OpenAPI::Map)) || OpenAPI::Map.new
      required = (input["required"]?.as?(Array(OpenAPI::Value))) || [] of OpenAPI::Value
      names.each do |name|
        properties[name] = OpenAPI::Map{"type" => "string"} unless properties.has_key?(name)
        required << name unless required.includes?(name)
      end
      input["properties"] = properties
      input["required"] = required
    end
  end
end
