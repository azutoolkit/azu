---
description: "Azu::MCP: offer endpoints to AI agents as MCP tools, with the request contract as the tool's input schema and the route's access rules applied to every call."
---

# MCP tools

`require "azu/mcp"` turns endpoints into [Model Context Protocol](https://modelcontextprotocol.io) tools. An
agent (Claude Code, Cursor, any MCP client) lists them and calls them over HTTP. It is opt-in (`require "azu"`
alone does not load it) and needs no extra shard. Only the endpoints that declare `mcp_tool` become tools. A
tool's arguments are the endpoint's request contract, and a call goes through the router like any request.
`Azu::MCP` is the server inside your app. It is not the `azu-mcp` development server, which lets coding agents
read and build your project.

<!-- prelude -->
```crystal
require "azu"
require "azu/mcp"

struct CreatePostRequest
  include Azu::Request

  getter title : String

  validate title, presence: true, size: 3..80

  def initialize(@title = "")
  end
end

struct PostResponse
  include Azu::Response
  include JSON::Serializable

  getter title : String

  def initialize(@title : String)
  end

  def render
    to_json
  end
end

struct CreatePostEndpoint
  include Azu::Endpoint(CreatePostRequest, PostResponse)

  post "/posts"
  description "Publish a blog post"
  mcp_tool "create_post", idempotent: false

  def call : PostResponse
    content_type "application/json"
    PostResponse.new(create_post_request.title)
  end
end
```

Serve the tools by putting the handler in the chain:

```crystal
app = Azu::App.default
handlers = [Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("blog", "1.0.0"))] of HTTP::Handler
app.server(app.default_handlers(handlers))
```

## API

### `mcp_tool` (endpoint macro)

| Parameter | Type | Default | Meaning |
|---|---|---|---|
| `name` | `String?` | the action name with `_` (`Posts::CreateEndpoint` is `posts_create`) | 1 to 128 letters, digits, `_`, `-` or `.` |
| `title` | `String?` | `nil` | A display name for the tool |
| `description` | `String?` | the endpoint's `description`, then its `summary`, then `"POST /posts"` | What the agent reads to decide whether to call it |
| `read_only` | `Bool?` | `true` for GET, `false` otherwise | `readOnlyHint` |
| `destructive` | `Bool?` | `true` for DELETE, left out otherwise | `destructiveHint`, given only for a tool that is not read-only |
| `idempotent` | `Bool?` | `true` for PUT and DELETE, left out otherwise | `idempotentHint` |
| `open_world` | `Bool?` | left out | `openWorldHint` |
| `confirm` | `Bool` | `false` | Every call asks the handler's `approval` first |
| `arguments` | `Hash` or `NamedTuple` | `nil` | Other names for arguments: `{review: "number"}` lets the agent write `review` for the route's `:number` (a path parameter or a field of the request) |

A hint that is left out lets the client assume the cautious default.

### `Azu::MCP::Handler.new`

| Parameter | Type | Default | Meaning |
|---|---|---|---|
| `app` | `Azu::App` | | The app whose routes are offered |
| `info` | `Azu::MCP::Info` | | `Info.new(name, version, title = nil)`, sent in the `initialize` answer |
| `path` | `String` | `"/mcp"` | Where the server answers |
| `allowed_origins` | `Array(String)` | `[]` | Browser origins allowed besides the request's own host |
| `instructions` | `String?` | `nil` | Text for the agent, sent in the `initialize` answer |
| `approval` | `Azu::MCP::Approval?` | `nil` | `Proc(Tool, Hash(String, JSON::Any), HTTP::Server::Context, Bool)`, which decides whether a `confirm: true` call may run |
| `on_initialize` | `Azu::MCP::OnInitialize?` | `nil` | `Proc(Client, HTTP::Server::Context, Nil)`, called on every `initialize` with `Client#name` and `Client#version` from the client's `clientInfo` |

### `Azu::MCP`

| Signature | Returns | Notes |
|---|---|---|
| `PROTOCOL_VERSIONS` | `Array(String)` | `2025-11-25`, `2025-06-18`, `2025-03-26`, newest first |
| `Catalog.new(app).tools` | `Array(Tool)` | The tools of `app`, as `tools/list` gives them |
| `Tool#definition` | `OpenAPI::Map` | One tool's definition: name, description, `inputSchema`, `outputSchema`, annotations |

## Behavior

- **Methods.** `initialize`, `ping`, `tools/list` and `tools/call`. Any other method is answered with
  JSON-RPC error `-32601`. A notification (`notifications/initialized`) gets `202` and no body. A batch
  (a JSON array) is refused with `-32600`.
- **Versions.** `initialize` answers with the client's `protocolVersion` when it is one of `PROTOCOL_VERSIONS`,
  and with the newest otherwise. A request whose `MCP-Protocol-Version` header names another version gets `400`.
- **Transport.** Streamable HTTP without a stream. POST with `Content-Type: application/json` gets a JSON answer;
  another content type gets `415`, GET and DELETE get `405`, and a body over 1 MiB gets `413`. No session is
  kept, so any node of a cluster can answer any request.
- **Origin.** A request with an `Origin` header is refused with `403` unless the origin is the request's own
  host or is listed in `allowed_origins`. This protects a server on `localhost` from DNS rebinding.
- **Input schema.** The contract's fields with their `validate` rules as keywords, built like the
  [OpenAPI](openapi.md) request schema. For GET, DELETE and HEAD this is the query form; otherwise it is the JSON
  body. The path's parameters are required arguments. Nested types are placed in `$defs`, so every schema is
  self-contained. A field's `@[Azu::Doc("...")]` becomes its `description` (see [OpenAPI](openapi.md#field-descriptions)).
- **Unknown arguments.** The input schema has `additionalProperties: false`. A call with an argument the tool
  does not take is a tool error that names the arguments it does take. Over HTTP the same request would ignore
  the extra field; for an agent, a misspelled name is a mistake it should hear about.
- **Aliases.** With `arguments:`, the schema and the error messages use the agent's names, and a call fills the
  route's field or path parameter from them. An alias naming neither a field nor a path parameter raises
  `ArgumentError` when the catalog is built.
- **Output schema.** The response's schema, given only when it is a JSON object (a `JSON::Serializable`
  response or `Response::Json(T)`). A successful call whose body is a JSON object returns it as
  `structuredContent` as well as text.
- **Calls.** The arguments fill the path's parameters. They become the query string of a GET or the JSON body
  otherwise, and the request goes to the app's router in process. The router's hooks (`requires:`, roles,
  permissions, MFA) and the endpoint (contract validation, `authorize`, before actions) run as for an HTTP
  request. A route declared `humans_only!` is not a tool (see [Agents](agents.md)). The caller is the principal
  that the handlers in front of the MCP handler authenticated. The
  `Authorization` and `X-Request-ID` headers are passed on.
- **Errors.** A refusal or failure (status 400 or higher) is a result with `isError: true` and the response
  body as text: the validation problems, or the missing permission. The agent can read it and change the
  call. A missing path argument and a path or query argument that is not a scalar are tool errors as well. An
  unknown tool, or arguments that are not an object, get JSON-RPC error `-32602`.
- **Authentication.** When `config.auth.enabled` is on, `Handler::Authentication` runs before the MCP handler
  and answers a request without credentials with `401` and `WWW-Authenticate`. That status tells an MCP
  client to sign in.
- **Approval.** A `confirm: true` tool runs only when `approval` returns `true`. Without an `approval` the call
  is refused with a message that asks the agent to have a person run it.
- **Catalog.** The tool list is built by the first request and kept: routes added later do not appear.

## Limits

- Tools only: there are no resources, prompts, sampling, elicitation or `listChanged` notifications, and no
  server-sent event stream.
- `tools/list` is not paginated.
- WebSocket routes, channels and hand-written routables cannot be tools.
- Handlers in the chain (CSRF, throttle, logging) run once for the request to `/mcp`, not once per tool call.

## See also

- [OpenAPI](openapi.md)
- [Structured input](structured.md)
- [Authentication and authorization](auth.md)
- [Agents](agents.md): `humans_only!` routes are not tools, and `Handler::AgentGate` gives agents tokens of their own
- [Endpoint](endpoint.md)
