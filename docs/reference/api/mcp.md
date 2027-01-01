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
| `description` | `String?` | the endpoint's `description`, then its `summary`, then `"POST /posts"` | What the agent reads to decide whether to call it. With `confirm: true`, "Each call needs a person's approval." follows it |
| `read_only` | `Bool?` | `true` for GET, `false` otherwise | `readOnlyHint` |
| `destructive` | `Bool?` | `true` for DELETE, left out otherwise | `destructiveHint`, given only for a tool that is not read-only |
| `idempotent` | `Bool?` | `true` for PUT and DELETE, left out otherwise | `idempotentHint` |
| `open_world` | `Bool?` | left out | `openWorldHint` |
| `confirm` | `Bool` | `false` | Every call asks the handler's `approval` first |
| `arguments` | `Hash` or `NamedTuple` | `nil` | Other names for arguments: `{review: "number"}` lets the agent write `review` for the route's `:number` (a path parameter or a field of the request) |
| `task` | `Bool` or `:required` | `nil` | The call may (`true`) or must (`:required`) run as an MCP task; see [Tasks](#tasks) |

A hint that is left out lets the client assume the cautious default.

### `Azu::MCP::Handler.new`

| Parameter | Type | Default | Meaning |
|---|---|---|---|
| `app` | `Azu::App` | | The app whose routes are offered |
| `info` | `Azu::MCP::Info` | | `Info.new(name, version, title = nil)`, sent in the `initialize` answer and in the `_meta` of every result of protocol 2026-07-28 |
| `path` | `String` | `"/mcp"` | Where the server answers |
| `allowed_origins` | `Array(String)` | `[]` | Browser origins allowed besides the request's own host (see [Origin](#behavior)) |
| `instructions` | `String?` | `nil` | Text for the agent, sent in the `initialize` and `server/discover` answers |
| `approval` | `Azu::MCP::Approval?` | `nil` | `Proc(Tool, Hash(String, JSON::Any), HTTP::Server::Context, Bool)`, which decides whether a `confirm: true` call may run |
| `client_confirm` | `Azu::MCP::ClientConfirm?` | `nil` | Asks the person in the agent's client before a `confirm: true` call runs; see [Asking in the client](#asking-in-the-client). Not together with `approval` |
| `on_initialize` | `Azu::MCP::OnInitialize?` | `nil` | `Proc(Client, HTTP::Server::Context, Nil)`, called on every `initialize` with `Client#name` and `Client#version` from the client's `clientInfo` |
| `on_client` | `Azu::MCP::OnClient?` | `nil` | The same `Proc`, called on every request of protocol 2026-07-28, which has no `initialize`. The client may leave its name out |
| `list_ttl` | `Time::Span` | `5.minutes` | How long a client of protocol 2026-07-28 may keep the `tools/list` and `server/discover` answers |
| `task_settings` | `Azu::MCP::TaskSettings` | `TaskSettings.new` | `poll_interval` (2 s), the `pollInterval` tasks suggest, and `wait` (30 s), how long `tasks/result` waits |

### `Azu::MCP`

| Signature | Returns | Notes |
|---|---|---|
| `PROTOCOL_VERSIONS` | `Array(String)` | The versions `initialize` negotiates: `2025-11-25`, `2025-06-18`, `2025-03-26`, newest first |
| `MODERN_VERSIONS` | `Array(String)` | The versions without a handshake: `2026-07-28` |
| `SUPPORTED_VERSIONS` | `Array(String)` | Both, newest first |
| `Catalog.new(app).tools` | `Array(Tool)` | The tools of `app` and of the apps mounted in it, as `tools/list` gives them |
| `Tool#definition` | `OpenAPI::Map` | One tool's definition: name, description, `inputSchema`, `outputSchema`, annotations |

## Behavior

- **Two protocols, one path.** A client that begins with `initialize` and a client of
  [protocol 2026-07-28](#protocol-2026-07-28) use the same address, and each request is answered in the protocol it
  is written in. The two points below are about the first kind; the rest of this section holds for both.
- **Methods.** `initialize`, `ping`, `tools/list`, `tools/call`, and with `azu/mcp/tasks` the
  [task methods](#tasks). Any other method is answered with
  JSON-RPC error `-32601`. A notification (`notifications/initialized`) gets `202` and no body. A batch
  (a JSON array) is refused with `-32600`.
- **Versions.** `initialize` answers with the client's `protocolVersion` when it is one of `PROTOCOL_VERSIONS`,
  and with the newest otherwise. A request whose `MCP-Protocol-Version` header names a version the server does not speak gets `400`, with JSON-RPC error `-32022` that lists the ones it does.
- **Transport.** Streamable HTTP without a stream. POST with `Content-Type: application/json` gets a JSON answer;
  another content type gets `415`, GET and DELETE get `405`, and a body over 1 MiB gets `413`. No session is
  kept, so any node of a cluster can answer any request.
- **Origin.** A request with an `Origin` header is refused with `403` unless the origin is the request's own
  host or is listed in `allowed_origins`. A request without an authenticated principal must also name that host by an IP
  address, `localhost` or a name under `.localhost`: any site can point its own domain name at your machine (DNS
  rebinding). If pages on your app's domain call the server without signing in, list the domain in `allowed_origins`. The
  handler sees a principal only when it stands after authentication in the chain. An authenticator that gives a principal
  to a caller without credentials (a guest, or a trusted loopback client) switches this check off: leave such callers
  without one here.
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
- **Calls.** The arguments fill the path's parameters. They become the query string of a GET or DELETE, or the
  JSON body otherwise, and the request goes to the app's router in process. The router's hooks (`requires:`, roles,
  permissions, MFA) and the endpoint (contract validation, `authorize`, before actions) run as for an HTTP
  request. A route declared `humans_only!` is not a tool, and under `c.auth.agents = :opt_in` neither is a
  route that is not public and does not let agents in (see [Agents](agents.md)). The caller is the principal
  that the handlers in front of the MCP handler authenticated. The
  `Authorization` and `X-Request-ID` headers are passed on.
- **Errors.** A refusal or failure (any status but a 2xx, a redirect included) is a result with `isError: true` and
  the response body as text: the validation problems, or the missing permission. The agent can read it and change the
  call. A missing path argument and a path or query argument that is not a scalar are tool errors as well. An
  unknown tool, or arguments that are not an object, get JSON-RPC error `-32602`.
- **Authentication.** When `config.auth.enabled` is on, `Handler::Authentication` runs before the MCP handler
  and answers a request without credentials with `401` and `WWW-Authenticate`. That status tells an MCP
  client to sign in.
- **Approval.** A `confirm: true` tool runs only when `approval` returns `true`. Without an `approval` the call
  is refused with a message that asks the agent to have a person run it.
- **Catalog.** The tool list is built by the first request and kept: routes added later do not appear. When
  two tools have the same name, the later one gets `_2` at the end, the next `_3`.

## Protocol 2026-07-28

This version of MCP has no handshake: every request says which version it speaks, which client sends it and what that
client can do. The server needs no setting for it. A request is read this way when its
`_meta["io.modelcontextprotocol/protocolVersion"]`, or its `MCP-Protocol-Version` header, names a version that is not in
`PROTOCOL_VERSIONS`.

```http
POST /mcp HTTP/1.1
Content-Type: application/json
Authorization: Bearer <token>
MCP-Protocol-Version: 2026-07-28
Mcp-Method: tools/call
Mcp-Name: create_post

{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
  "name": "create_post", "arguments": {"title": "Hello"},
  "_meta": {
    "io.modelcontextprotocol/protocolVersion": "2026-07-28",
    "io.modelcontextprotocol/clientInfo": {"name": "ExampleClient", "version": "1.0.0"},
    "io.modelcontextprotocol/clientCapabilities": {}}}}
```

- **Methods.** `server/discover`, `tools/list`, `tools/call`, and with `azu/mcp/tasks` `tasks/get`, `tasks/update` and
  `tasks/cancel`. `server/discover` answers `supportedVersions`,
  `capabilities` and `instructions`; a client may call it first or not at all.
- **Results.** Every result has a `resultType` (`complete`, `task` for a call that became a task, `input_required` for a
  question) and names the server in
  `_meta["io.modelcontextprotocol/serverInfo"]`.
- **Caching.** `tools/list` and `server/discover` carry `ttlMs` (from `list_ttl`) and `cacheScope: "private"`: a client
  may keep the answer, a cache shared by several people must not. The tools are sorted by name, so the list is the same
  text each time.
- **Headers.** `MCP-Protocol-Version`, `Mcp-Method` and `Mcp-Name` (the tool's name, or the `taskId`) repeat the body for
  proxies. The
  server compares them with the body and refuses a request where they differ or are missing. A name that plain ASCII
  cannot carry is sent as `=?base64?<value>?=`.
- **Who asks.** `clientInfo` is what the client says about itself. Use it (`on_client`) for a log or a page, never to
  decide what a caller may do.
- **Tasks** work differently for these clients: see [The tasks extension](#the-tasks-extension).

| Problem | Status | JSON-RPC code |
|---|---|---|
| A header is missing or differs from the body | 400 | `-32020` |
| A version the server does not speak; `data.supported` lists the ones it does | 400 | `-32022` |
| `protocolVersion` or `clientCapabilities` is missing from `_meta` | 400 | `-32602` |
| `id` is `null` or a fraction | 400 | `-32600` |
| The answer needs something the client did not declare: the tasks extension or `elicitation`; `data.requiredCapabilities` names it | 400 | `-32021` |
| An unknown method, `initialize`, `ping`, `tasks/result` and `tasks/list` included | 404 | `-32601` |
| An unknown tool, or arguments that are not an object | 200 | `-32602` |

### Asking in the client

A client that can show its user a form (it declares `elicitation`) can ask before a `confirm: true` tool runs:

```crystal
app = Azu::App.default
mcp = Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("blog", "1.0.0"),
  client_confirm: Azu::MCP::ClientConfirm.new)
```

The call is answered with `resultType: "input_required"`, a question that shows the tool and its arguments, and a signed
`requestState`. The client asks its user and sends the call again with the answer. Only `accept` runs the tool.
Arguments longer than 4000 characters are a tool error: nobody can agree to what the question leaves out.

> **This does not prove that a person agreed.** The answer comes from the agent's client, which could make it up. It
> stops an honest agent from doing what its user did not want. Where a person must decide, use `approval`, or a tool that
> runs as a task and waits for `Runs.approve` in your app. A tool declared both `confirm: true` and `task:` is never
> run on the client's answer while `azu/mcp/tasks` is loaded: it becomes a task, or is refused for a client without tasks.

| `ClientConfirm.new` | Type | Default | Meaning |
|---|---|---|---|
| `secret` | `String` | `MCP_SECRET` | Signs `requestState`; the same on every server. Unset, it is random in development and an error in production and staging (`Azu::Env.secret`) |
| `ttl` | `Time::Span` | `5.minutes` | How long the question can be answered |
| `store` | `Azu::Cache::Store` | a `MemoryStore` of its own | Remembers which questions were answered. With several servers give a `RedisStore`; otherwise an answer could be used once on each. A `NullStore` remembers nothing |

An answer is good for one call: the same caller, tool and arguments, within `ttl`, once. Anything else gets `-32602`.
Clients of the earlier protocol cannot be asked, so their `confirm: true` calls are refused as without an `approval`.

## Tasks

A tool that takes long, or that a person must allow, can run as an MCP task (protocol `2025-11-25`). The call is
answered at once, a worker makes it as a durable [run](runs.md), and the agent asks how it is going. Tasks need
`require "azu/mcp/tasks"`, which loads `azu/runs` (joobq `~> 0.9` and Redis), and a worker process that runs
`Azu::Runs.worker`. A worker process without an `MCP::Handler` calls the tools of `Azu::App.default`; for another app, set
`Azu::MCP::Tasks.app = app` there.

```crystal
require "azu/mcp/tasks"

struct ImportRequest
  include Azu::Request

  getter url : String

  def initialize(@url = "")
  end
end

struct ImportEndpoint
  include Azu::Endpoint(ImportRequest, PostResponse)

  post "/imports"
  require_permissions :posts_write
  mcp_tool "import_posts", task: true, confirm: true

  def call : PostResponse
    content_type "application/json"
    PostResponse.new(import_request.url)
  end
end

# Who may allow a confirm: true task (any person by default; an agent never does).
Azu::MCP::Tasks.approve_by = Azu::Access.role("editor")
```

- **Declared.** `initialize` answers the `tasks` capability (`list`, `cancel`, `requests.tools.call`), and
  `tools/list` gives a task tool `execution.taskSupport`: `optional` for `task: true`, `required` for
  `task: :required`. Without `azu/mcp/tasks` neither is sent and every call runs at once.
- **Starting.** A `tools/call` with `params.task` answers a `CreateTaskResult`: `taskId`, `status: "working"`,
  `createdAt`, `lastUpdatedAt`, `ttl: null` and `pollInterval`. `params.task` on a tool without `task:`, and a
  `task: :required` tool called without it, get `-32601`. A task needs a signed-in caller: without a principal
  the call gets `-32600`.
- **Who the call runs as.** The worker never saw the request, and the token is not stored. The run keeps a
  `Runs::Snapshot` of the caller: id, roles, permissions and scopes, MFA, and for an agent its delegator. The
  worker rebuilds the principal from it, so the route's `requires:`, roles and `authorize` decide as they would
  have. `Runs.config.principal` replaces that with your own lookup (see [Runs](runs.md#who-a-step-acts-as)).
- **`tasks/get`.** The task, with `status` `working`, `completed`, `failed` or `cancelled`. A task waiting for
  approval is `working` with `statusMessage` "waiting for a person's approval". A call whose result has
  `isError` is `failed`, with the error's text as `statusMessage`.
- **`tasks/result`.** The call's `CallToolResult`, exactly as a call without a task would have answered it, with
  `_meta["io.modelcontextprotocol/related-task"]`. A task that never made the call (declined, no answer within a
  day, cancelled, a caller who may no longer act) answers a result with `isError` that says why. It waits up to
  `task_settings.wait` for a working task; after that it answers `-32603` "still working", and the agent polls
  `tasks/get` and asks again.
- **`tasks/cancel`.** Cancels a task that has not finished and answers it as `cancelled`. A finished task gets
  `-32602`.
- **`tasks/list`.** The caller's tasks, newest first, 50 a page, with an opaque `nextCursor`.
- **Isolation.** A task belongs to the principal that called: anyone else, and an unknown `taskId`, get `-32602`
  `No task <id>` on `tasks/get`, `tasks/result` and `tasks/cancel`, and do not see it in `tasks/list`.
- **Approval.** With `task: true`, `confirm: true` does not refuse: the task waits at the step `confirm` until a
  person calls `Azu::Runs.approve(task_id, "confirm", principal: person)` (from your own page, or `azu
  runs:approve`). A decline fails the task with the note. The handler's `approval` proc still decides calls made
  without a task.
- **Retention.** Finished tasks stay until JoobQ's `Retention` removes them, so `ttl` is `null`.

### The tasks extension

A client of protocol 2026-07-28 says that it understands tasks by declaring the
[extension](https://github.com/modelcontextprotocol/ext-tasks) `io.modelcontextprotocol/tasks` in its capabilities. The
endpoints and the worker are the same as above. What the client sees differs:

- **The server decides.** Each call of a `task:` tool by such a client is answered with a task
  (`resultType: "task"`, `taskId`, `status`, `ttlMs`, `pollIntervalMs`); `params.task` is ignored. A `task: true` tool runs
  at once for a client that does not declare the extension and for a caller who is not signed in. A `task: :required` tool
  gets `-32021` without the extension.
- **`tasks/get`** brings the outcome too: `result` for a `completed` task, `error` for a `failed` one. A tool that answered
  an error is `completed` with `isError: true`; `failed` is a call that never ran (declined, no answer within a day, a
  caller who may no longer act).
- **`tasks/cancel`** is acknowledged with an empty result, also when the task has finished.
- **`tasks/update`** is acknowledged and changes nothing: a task here never asks its client. A `confirm: true` task waits
  for a person in your app, and its `statusMessage` says so.
- There is no `tasks/result` and no `tasks/list`. A task is shown to its caller only, whichever protocol started it.

## Limits

- Tools only: there are no resources, prompts, sampling or `listChanged` notifications, no elicitation besides `client_confirm`, and no
  server-sent event stream (so no task notifications: agents poll `tasks/get`).
- `tasks/result` waits at most `task_settings.wait`, not until the task ends: an HTTP request without a stream
  cannot be held open for hours.
- A worker that stops during a task's call may make the call again on another worker: a tool that runs as a task
  should be safe to repeat.
- `tools/list` is not paginated.
- WebSocket routes, channels and hand-written routables cannot be tools.
- Handlers in the chain (CSRF, throttle, logging) run once for the request to `/mcp`, not once per tool call.

## See also

- [OpenAPI](openapi.md)
- [Let a model use your app](../../how-to/real-time/let-a-model-use-your-app.md): the same tools for a model on your own page
- [Structured input](structured.md)
- [Authentication and authorization](auth.md)
- [Agents](agents.md): `humans_only!` routes are not tools, and `Handler::AgentGate` gives agents tokens of their own
- [Endpoint](endpoint.md)
