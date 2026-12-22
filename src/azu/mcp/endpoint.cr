module Azu
  module Endpoint(Request, Response)
    # Offers this endpoint to AI agents as an MCP tool (`require "azu/mcp"`, served by `Azu::MCP::Handler`).
    #
    # ```
    # struct CreatePostEndpoint
    #   include Azu::Endpoint(CreatePostRequest, PostResponse)
    #
    #   post "/posts"
    #   require_permissions :posts_write
    #   mcp_tool "create_post", description: "Publish a blog post", idempotent: false
    # ```
    #
    # The tool's arguments are the request contract's fields (and the path's parameters), described with the
    # contract's `validate` rules; its output schema is the response's. A call runs through the router like a
    # request, so the route's access rules and the contract's validation apply to the agent too.
    #
    # The name defaults to the endpoint's action name (`Posts::CreateEndpoint` is `posts_create`). The hints
    # (`read_only`, `destructive`, `idempotent`, `open_world`) tell the client how careful to be; left out, they
    # follow the HTTP method. `confirm: true` makes every call ask the handler's `approval` first.
    #
    # `task: true` lets an agent run a call as an MCP task: answered at once, run by a worker as a durable run
    # (`require "azu/mcp/tasks"`, which needs azu/runs), and read with `tasks/get` and `tasks/result`. With
    # `confirm: true` the task waits for a person's approval instead of being refused. `task: :required` refuses
    # a call that is not a task.
    #
    # `arguments` gives an argument another name than the field or path parameter it fills: with
    # `arguments: {review: "number"}` the agent writes `review` for the route's `:number`.
    macro mcp_tool(name = nil, *, title = nil, description = nil, read_only = nil, destructive = nil, idempotent = nil, open_world = nil, confirm = false, arguments = nil, task = nil)
      ::Azu::MCP.declare({{ @type.name.stringify }}, ::Azu::MCP::ToolOptions.new(
        name: {{ name }},
        title: {{ title }},
        description: {{ description }},
        read_only: {{ read_only }},
        destructive: {{ destructive }},
        idempotent: {{ idempotent }},
        open_world: {{ open_world }},
        confirm: {{ confirm }},
        task: {% if task == true %}"optional"{% elsif task %}{{ task.id.stringify }}{% else %}nil{% end %},
        arguments: {% if arguments %}{ {% for argument, field in arguments %}{{ argument.id.stringify }} => {{ field.id.stringify }}, {% end %} } of String => String{% else %}nil{% end %},
      ))
    end
  end
end
