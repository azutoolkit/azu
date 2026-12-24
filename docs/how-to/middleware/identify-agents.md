---
description: "Let AI agents call your Azu app with tokens of their own, keep people's decisions for people with humans_only!, and accept agents acting for a person with require_delegation."
---

# Identify AI agents

AI agents (a coding agent, a support bot, an MCP client) call your app. You want to know which calls come from an
agent and which person it acts for. You also want some actions kept for people. This guide gives agents tokens of
their own, guards the paths they use, and marks what they may and may not do. The types and options are in
[Agents](../../reference/api/agents.md).

<!-- prelude -->
```crystal
require "azu"

struct TextResponse
  include Azu::Response

  def initialize(@text : String)
  end

  def render
    @text
  end
end
```

## 1. Give each agent a token

Make the token once, show it once, and keep only its digest. A prefix makes a leaked token easy to recognise:

```crystal
record AgentRecord, id : String, name : String, supervisor : String, token_digest : String

token = Azu::Auth::AgentToken.generate("app_") # show this to the person who made the agent
agent = AgentRecord.new("agent:1", "triage", "ada", Azu::Auth::AgentToken.digest(token))
```

## 2. Guard the paths agents use

`Handler::AgentGate` lets a request to those paths through only with a known token. The agent becomes the request's
principal. Put it before `Handler::Authentication`, which keeps that principal:

```crystal
AGENTS = {} of String => Azu::Auth::Agent # token digest => agent, in your database in practice

app = Azu::App.default
gate = Azu::Handler::AgentGate.new(paths: ["/mcp", "/mcp/", "/api/v1/"], prefix: "app_",
  public_paths: ["/api/v1/openapi.json"]) do |token, _context|
  AGENTS[Azu::Auth::AgentToken.digest(token)]?
end
app.server(app.default_handlers([gate, Azu::Handler::Authentication.new(app.config)] of HTTP::Handler))
```

A request without a known token gets `401`, and a page of another site gets `403`. Too many calls get `429`. All
three answers are JSON.

## 3. Keep decisions for people

Declare `humans_only!` on an endpoint an agent must never call: approving, paying, deleting an account. An agent
gets `403 humans_only`, whether or not it acts for a person, and the endpoint is not offered as an MCP tool:

```crystal
struct ApproveEndpoint
  include Azu::Endpoint(Azu::Request, TextResponse)

  post "/reviews/:id/approve"
  require_role :member
  humans_only!

  def call : TextResponse
    TextResponse.new("approved")
  end
end
```

## 4. Accept agents that act for a person

When a person lets an agent act for them, the authorization server exchanges the person's token for one whose
`act` claim names the agent (RFC 8693 token exchange). Azu reads that token as an `Azu::Auth::Agent` whose
`delegator` is the person. `require_delegation` lets an agent call only in that case, with the scopes listed:

```crystal
struct CommentEndpoint
  include Azu::Endpoint(Azu::Request, TextResponse)

  post "/reviews/:id/comments"
  require_role :member
  require_delegation "reviews:comment"

  def call : TextResponse
    agent = principal!.as?(Azu::Auth::Agent)
    TextResponse.new(agent ? "#{agent.agent_id} commented for #{agent.delegator.try(&.id)}" : "commented")
  end
end
```

## 5. Close every other route to agents (optional)

With `c.auth.agents = :opt_in`, an agent reaches only the routes that say `agents_allowed!` or
`require_delegation`. Any other route answers `403 agents_not_allowed`:

```crystal
Azu::App.default.config.auth.agents = :opt_in
```

## 6. Test it

```crystal
require "azu/testing"

client = Azu::Testing::Client.new(Azu::App.default)
client.as_agent("app_...").post("/reviews/1/approve") # 403 humans_only
```

## See also

- [Agents](../../reference/api/agents.md)
- [MCP tools](../../reference/api/mcp.md)
- [Authenticate and authorize requests](authenticate-and-authorize.md)
