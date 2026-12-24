module Azu
  module AI
    class Assistant
      # :nodoc: The app's tools, and one call of them for the person.
      class Toolbox
        @@catalog : Tuple(App, MCP::Catalog)? = nil
        @@lock = Mutex.new

        # The tools of *app*, built once, and again when a tool is not among them: routes can have been added since.
        def self.catalog(app : App, needed : Enumerable(String)) : MCP::Catalog
          @@lock.synchronize do
            if (built = @@catalog) && built[0].same?(app) && (app.router.frozen? || needed.all? { |name| built[1][name]? })
              return built[1]
            end
            MCP::Catalog.new(app).tap { |catalog| @@catalog = {app, catalog} }
          end
        end

        # What the model is told of the tools *names*. A provider takes no dot in a name, and at most 64 characters.
        def self.specs(app : App, names : Array(String)) : Array({String, ToolSpec})
          raise ArgumentError.new("Name the tools the assistant may use") if names.empty?
          catalog = catalog(app, names)
          specs = names.uniq.map do |name|
            tool = catalog[name]? || raise ArgumentError.new("This app has no tool #{name.inspect} that an agent may call (mcp_tool)")
            raise ArgumentError.new("#{name} runs only as an MCP task, which an assistant does not start") if tool.task_required?
            {name, ToolSpec.new(name.gsub('.', '_')[0, 64], tool.description, JSON.parse(OpenAPI.encode(tool.input_schema)))}
          end
          raise ArgumentError.new("Two of the tools have the same name for the model") unless specs.map(&.[1].name).uniq!.size == specs.size
          specs
        end

        def initialize(@app : App, @person : Auth::Principal, @id : String, @context : HTTP::Server::Context?, names : Array(String))
          raise Refused.new("An assistant acts for a person, not for an agent") if @person.agent?
          raise Refused.new("#{@person.id} has not finished enrolling") if @person.enrolment_pending?
          @catalog = Toolbox.catalog(@app, names)
        end

        def [](name : String) : MCP::Tool?
          @catalog[name]?
        end

        # Raises `Refused` once the person's sign-in has ended.
        def check_person : Nil
          context = @context || bare_context
          raise Refused.new("The sign-in of #{@person.id} is no longer valid") unless @person.valid?(context)
        end

        # The endpoint's answer and whether it is an error.
        def call(tool : MCP::Tool, arguments : Hash(String, JSON::Any)) : {String, Bool}
          headers = HTTP::Headers{"Host" => @context.try(&.request.headers["Host"]?) || "localhost"}
          RequestContext.current_id.try { |id| headers["X-Request-ID"] = id }
          result = MCP::Invocation.call(@app, tool, arguments, principal: agent, headers: headers,
            remote_address: @context.try(&.request.remote_address))
          text = result["content"].as(Array(OpenAPI::Value)).first.as(OpenAPI::Map)["text"].as(String)
          {text, result["isError"] == true}
        end

        # What the endpoints see: an agent with what the person may do and no more, as a token issued for one says it.
        # It never counts as verified by a second factor, also not to code that reads the claims.
        private def agent : Auth::Agent
          identity = @person.as?(Auth::Identity)
          # An agent has one list. Where the person's token has fewer scopes than the person has permissions, the fewer count.
          permissions = @person.permissions.to_a & @person.scopes.to_a
          claims = @person.claims.reject("amr", "acr", "mfa", "mfa_verified")
          Auth::Agent.new(@id, nil, @person.roles.to_a, permissions, delegator: @person,
            metadata: identity.try(&.metadata) || {} of String => String, claims: claims)
        end

        private def bare_context : HTTP::Server::Context
          context = HTTP::Server::Context.new(HTTP::Request.new("POST", "/"), HTTP::Server::Response.new(IO::Memory.new))
          context.principal = @person
          context
        end
      end
    end
  end
end
