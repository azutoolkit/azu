---
description: "Set an Azu project up for AI coding agents: AGENTS.md, the Azu MCP server in Claude Code or Cursor, request contracts offered to agents as tools and schemas, and azu verify as the last step."
---

# Work with coding agents

This guide sets a project up so a coding agent (Claude Code, Cursor, Codex or another) can find its way
around, change code and check its own work. It then shows how to offer your app's own contracts to agents.

Before you start: you need the [Azu CLI](https://azutoolkit.org/docs/cli/) (0.1.77 or newer for
`azu verify`) and Azu 1.7.0 or newer for `azu/mcp` and `Azu::Structured`.

## 1. Give the project a guide for agents

A new project already has one: `azu new` writes `AGENTS.md` and a `CLAUDE.md` that imports it
(`--no-agents` skips them). For a project that has none:

```bash
azu agents:init --dry-run   # lists the files, writes nothing
```

```bash
azu agents:init --mcp       # AGENTS.md, CLAUDE.md and .mcp.json for the Azu MCP server
```

Files that exist are kept; `--force` replaces them. `AGENTS.md` tells an agent:

- to start with `azu context --json`, which describes the project from its files (versions, database,
  models, routes, jobs, the names in `.env.example`) without compiling anything;
- that every command takes `--json` and answers with one JSON document and an exit code: `0` done, `1` it
  ran and failed, `2` the call was wrong and nothing changed;
- where each layer lives, and the rules the code follows;
- that the documentation of the installed versions is in `lib/azu/docs`, `lib/cql/docs` and
  `lib/joobq/docs`, to be read there and not answered from memory;
- to finish with `azu verify`.

`azu doctor` has an `agents` check: it says whether the project has an `AGENTS.md`, and warns when
`.mcp.json` starts a server that is not installed.

## 2. Connect the Azu MCP server

The Azu Toolkit MCP server (`azu-mcp`, from [azutoolkit/mcp](https://github.com/azutoolkit/mcp)) gives an
assistant the source and docs of the installed versions, compiler diagnostics, generators as reviewed plans,
and the telemetry of the running app. It is installed separately from the CLI, runs on your machine over
stdio, and is in preview.

Name the project in a configuration file you own, outside the project:

```yaml
# ~/.config/azu-mcp/config.yml
workspaces:
  blog:
    root: /absolute/path/to/blog
    trusted: true
```

Trusting a workspace lets the server compile and run that project's code as your user. Trust only projects
whose macros and initializers you would run yourself.

Check it, then register it with your client:

```bash
azu mcp check --config ~/.config/azu-mcp/config.yml
```

**Claude Code:**

```bash
claude mcp add --transport stdio azu -- /absolute/path/to/azu-mcp serve --config /absolute/path/to/config.yml
```

**Cursor, and other clients that read an `mcpServers` JSON file:** paste what this prints into the client's
MCP configuration (for Cursor, `.cursor/mcp.json` in the project):

```bash
azu mcp setup /absolute/path/to/config.yml
```

Use absolute paths: a graphical client often has another `PATH` than your terminal. `azu mcp` never edits a
client's settings itself.

## 3. Offer your contracts to agents

The two steps above are for agents that write your code. This one is for agents that *use your app*. A
request contract already says what an endpoint accepts, so the same struct can be given to an agent in
three forms.

**As an MCP tool.** `mcp_tool` on an endpoint makes it a tool; the handler serves it at `/mcp`:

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

```crystal
app = Azu::App.default
handlers = [Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("blog", "1.0.0"))] of HTTP::Handler
app.server(app.default_handlers(handlers))
```

The agent sees the contract as the tool's input schema, with the `validate` rules as keywords:

```json
{
  "name": "create_post",
  "description": "Publish a blog post",
  "inputSchema": {
    "type": "object",
    "properties": {
      "title": {"type": "string", "minLength": 3, "maxLength": 80}
    },
    "required": ["title"],
    "additionalProperties": false
  }
}
```

A call goes through the router as the caller the `/mcp` request authenticated, so the route's roles, scopes
and policies apply. A refusal or a validation failure comes back as a tool error with the response body, which
the agent can read and correct. Add `confirm: true` to a tool whose calls a person should approve first. See
[MCP tools](../../reference/api/mcp.md).

**As a JSON Schema**, for a model's structured output or any other caller:

```crystal
Azu::Structured.schema(CreatePostRequest) # the contract as JSON Schema (2020-12)
```

**As the check on what comes back.** `Azu::Structured.parse` reads JSON into the contract and applies the
same rules an HTTP request gets:

```crystal
result = Azu::Structured.parse(CreatePostRequest, %({"title": "Hi"}))
result.ok?                   # => false
result.problems.map(&.field) # => ["title"]
```

`problems` is JSON-serializable, so it can go back to the model as the reason to try again. See
[Structured input](../../reference/api/structured.md). The OpenAPI document is built from the same
contracts: [Publish your OpenAPI document](../api/publish-openapi.md).

## 4. Finish with one check

```bash
azu verify --json
```

With Azu CLI 0.1.81 or newer it runs seven steps in this order and stops at the first failure: `format`,
`compile` (a type check), `contracts` (the promises pinned in `azu.contracts.lock`), `models`
([Verify](../../reference/api/verify.md) on the durable runs and the routes' access rules), `verified`
(stricter rules for types marked `@[Azu::Verified]`), `lint` and `specs`. A step the project has nothing for
is skipped, with the reason. The document names the step that failed (`failed_step`) and carries that step's
diagnostics: the files to format, the compiler's file, line and message, the findings, the lint issues or the
failing examples. Exit code `0` means every step passed.

## Verify

- `azu doctor` reports the `agents` check as ok.
- Your client lists the `azu` MCP server and its tools.
- `POST /mcp` with `{"jsonrpc":"2.0","id":1,"method":"tools/list"}` and `Content-Type: application/json`
  lists `create_post`.
- `azu verify` exits with `0`.

## See also

- [MCP tools](../../reference/api/mcp.md)
- [Structured input](../../reference/api/structured.md)
- [Simulate your app](../testing/simulate-your-app.md), whose binary serves its runs to agents with `--mcp`
