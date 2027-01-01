---
description: "Agent identity in Azu: Azu::Auth::Agent, delegated tokens (RFC 8693 act), humans_only! and require_delegation, Handler::AgentGate, agent tokens, and agents in OpenAPI, MCP and audit events."
---

# Agents

An AI agent that calls your app is a principal of its own kind: `Azu::Auth::Agent`. It is not a person and it
does not sign in with a cookie. Azu knows when the caller is an agent, and whether it acts for a person. A route
can refuse agents (`humans_only!`), let them in only for a person (`require_delegation`), or open itself to them
(`agents_allowed!`). These rules apply to every call, whether over HTTP or as an [MCP tool](mcp.md). They also
appear in the [OpenAPI](openapi.md) document and in audit events.

An agent gets in two ways:

- **With a token your app gave it.** `Handler::AgentGate` checks the bearer token on the paths you open to
  agents, and makes the agent the request's principal.
- **With a delegated token.** An authorization server (Authly) issues it by token exchange: the token's `sub` is
  the person and its `act` claim names the agent. `Identity.from_claims` reads such a token as an `Agent` whose
  `delegator` is the person, so `c.auth.jwt` and `c.auth.authly` give you agents with no extra code.

<!-- prelude -->
```crystal
require "azu"

struct ReviewResponse
  include Azu::Response

  def initialize(@text : String)
  end

  def render
    @text
  end
end

struct ApproveReviewEndpoint
  include Azu::Endpoint(Azu::Request, ReviewResponse)

  post "/reviews/:id/approve"
  require_role :member
  humans_only!

  def call : ReviewResponse
    ReviewResponse.new("approved by #{principal!.id}")
  end
end

struct CommentEndpoint
  include Azu::Endpoint(Azu::Request, ReviewResponse)

  post "/reviews/:id/comments"
  require_role :member
  require_delegation "reviews:comment"

  def call : ReviewResponse
    ReviewResponse.new("commented")
  end
end
```

## API

### `Azu::Auth::Agent`

A subclass of `Azu::Auth::Identity`, so roles, scopes, claims and `valid?` behave as they do for any principal.

| Signature | Returns | Notes |
|---|---|---|
| `Agent.new(id, name = nil, roles = [], permissions = [], *, delegator = nil, supervisor = nil, client = nil, chain = nil, auth_scheme = :agent, metadata = {}, claims = {}, validator = nil)` | `Agent` | |
| `#agent_id` | `String` | The same as `id` |
| `#agent?` | `Bool` | Always `true` |
| `#delegator` | `Principal?` | The person the agent acts for: the token's subject |
| `#delegated?` | `Bool` | `true` when it has a delegator |
| `#supervisor` | `String?` | Who answers for the agent, when the app records one |
| `#client` | `String?` | The OAuth client or program the agent runs as (`act.client_id`, else the token's `cid`) |
| `#chain` | `Array(String)` | The actors, current first: `act.sub`, then each nested `act.sub` (at most 16) |
| `#auth_scheme` | `Symbol` | `:agent` by default. Not `:cookie`, so the CSRF header guard does not apply |

`Principal#agent?` is `false` and `Principal#human?` is `true` for every other principal.

### Delegated tokens

`Azu::Auth::Identity.from_claims(payload)` returns an `Agent` when `payload["act"]` is an object with a `sub`
([RFC 8693, section 4.1](https://www.rfc-editor.org/rfc/rfc8693#section-4.1)). The agent has the token's roles and
scope, and its delegator is the `Identity` that the rest of the claims describe. The issuer is expected to have
narrowed the scope to what the person allowed the agent. A token without `act` reads as before.

An agent can also hold its token bound to a key of its own (DPoP, RFC 9449: `cnf.jkt`), so a leaked token is
useless without the key. `c.auth.authly(verifier, dpop_url: ...)` takes such a token with `Authorization: DPoP` and
a proof. A key-bound token sent as a bearer token is refused. See [DPoP](auth.md#dpop-rfc-9449).

### Access rules

| Endpoint macro | `Azu::Access` | Route option | An agent that breaks it gets |
|---|---|---|---|
| `humans_only!` | `Access.humans_only` | `humans_only: true` | `403 humans_only` |
| `require_delegation(*scopes)` | `Access.delegated(*scopes)` | `delegation: [...]` | `403 delegation_required` unless it is delegated and holds every scope |
| `agents_allowed!` | `Access.agents_allowed` | `agents_allowed: true` | (opens the route under `c.auth.agents = :opt_in`) |

A person passes `require_delegation` and `agents_allowed!`. Rules compose with `&`, like roles: `humans_only` wins
over `agents_allowed`, and the delegation scopes of both sides add up. `Requirement#agent_refusal(principal, opt_in)`
returns the refusal code, or nil.

### Configuration (`c.auth`)

| Option | Type | Default | Meaning |
|---|---|---|---|
| `agents` | `Symbol` | `:allowed` | `:allowed`: agents may call every route that does not say `humans_only!`. `:opt_in`: only routes that say `agents_allowed!` or `require_delegation`. Any other route answers `403 agents_not_allowed` |
| `agent_messages` | `Hash(String, String)` | | The messages sent with `humans_only`, `delegation_required` and `agents_not_allowed` |

### `Azu::Handler::AgentGate`

| Parameter | Type | Default | Meaning |
|---|---|---|---|
| `paths` | `Enumerable(String)` | | The paths it guards. One ending in `/` is a prefix (`"/api/v1/"`); the others are exact (`"/mcp"`). The MCP server also answers at `/mcp/`, so name both |
| `lookup` (or a block) | `Proc(String, HTTP::Server::Context, Auth::Agent?)` | | The agent a bearer token belongs to, or nil |
| `prefix` | `String?` | `nil` | With one, a token without this shape (`AgentToken.shaped?`) is refused before `lookup` runs |
| `public_paths` | `Enumerable(String)` | `[]` | Exact paths inside `paths` that need no token (an OpenAPI document) |
| `allowed_origins` | `Enumerable(String)` | `[]` | Browser origins allowed besides the request's own host |
| `rate_limits` | `Throttle::Limits?` | 300 calls a minute, then 30 s | Per agent. `nil` turns it off |
| `failure_limits` | `Throttle::Limits?` | 20 calls with a missing or unknown token a minute, then 60 s | Per client address. `nil` turns it off |
| `store` | `Throttle::Store?` | `Throttle::Store::Memory` | Where the counts are kept: `Throttle::Store.from_env` counts across instances in Redis |
| `realm` | `String` | `"agents"` | The `WWW-Authenticate` realm |
| `unauthorized_message` | `String` | | The message of the 401 answer |
| `on_seen` | `Proc(Auth::Agent, HTTP::Server::Context, Nil)?` | `nil` | Called for every request the gate lets through (record when an agent last called) |
| `config` | `Configuration?` | the current one | Whose `trusted_proxies` decide the client address |

`#guarded?(path)` says whether a path needs a token, and `#reset` forgets the counts.

### `Azu::Auth::AgentToken`

| Signature | Returns | Notes |
|---|---|---|
| `generate(prefix)` | `String` | The prefix followed by 32 random bytes in URL-safe Base64. The prefix is 2 to 8 lowercase letters and `_`; any other raises `ArgumentError` |
| `digest(token)` | `String` | SHA-256, hex. Store this, never the token |
| `hint(token)` | `String` | The last four characters |
| `shaped?(text, prefix)` | `Bool` | Whether `text` can be a token with `prefix` |

### `Azu::Auth::Origin`

| Signature | Returns | Notes |
|---|---|---|
| `allowed?(request, allowed = [], *, any_host = true)` | `Bool` | True without `Origin`, for an origin in `allowed`, and for one whose host and port are the request's `Host`. `MCP::Handler` uses it too. With `any_host: false` the request's own host counts only when `fixed_host?(host)` is true: an IP address, `localhost` or a name under `.localhost`, which DNS rebinding cannot forge. `MCP::Handler` passes it for requests without a principal |

## Behavior

- **Order.** Put `AgentGate` before `Handler::Authentication`. A principal that an earlier stage set is kept
  (still subject to `valid?`), so the authenticator only runs for requests the gate does not guard.
- **Answers.** The gate's own refusals are `{"error": {"code", "message"}}` with `Cache-Control: no-store`, a header it also sets for the calls it lets
  through:
  - `401 unauthorized` with `WWW-Authenticate: Bearer realm="agents"`;
  - `403 forbidden_origin`;
  - `429 too_many_requests` with `Retry-After`.

  For a request it lets through, the gate sets `Accept: application/json`. The router's and the endpoints' errors
  then come as JSON too.
- **Cookies.** The gate never reads one, so a browser signed in to the app cannot act as an agent.
- **Where the rules are checked.** In `Auth::Authorize`, after routing and before the action, ahead of the role
  check. `satisfied_by?` and `role_and_permissions_satisfied_by?` also return `false` for an agent the rules
  refuse, so a `Policy` that asks them agrees.
- **MCP.** A route declared `humans_only!` is not a tool. Under `c.auth.agents = :opt_in`, neither is one that
  does not opt in.
- **OpenAPI.** An operation gets `x-agent-access`:
  - `"humans-only"`;
  - `"delegated"`, with `x-required-delegation-scopes`;
  - `"allowed"`.

  It is left out when the route says nothing about agents.
- **Audit.** `Instrumentation::AuditEvent#agent_id` and `#delegator_id` name the agent and the person it acted
  for, read from the event's principal.
- **Testing.** `Azu::Testing::Client#as_agent(token)` sends the token with every request and drops the client's
  cookies.

## Example

The prelude's endpoints, with a gate in front of `/api/v1/` and every route closed to agents unless it opts in:

```crystal
TOKENS = {} of String => Azu::Auth::Agent

app = Azu::App.default
app.config.auth.roles = [:member]
app.config.auth.agents = :opt_in
app.config.auth.authenticate { |_context| nil.as(Azu::Auth::Principal?) }

gate = Azu::Handler::AgentGate.new(paths: ["/mcp", "/mcp/", "/api/v1/"], prefix: "app_") do |token, _context|
  TOKENS[Azu::Auth::AgentToken.digest(token)]?
end
app.server(app.default_handlers([gate, Azu::Handler::Authentication.new(app.config)] of HTTP::Handler))
```

A policy reads the same principal:

```crystal
record Review, id : Int64, author_id : String

struct ReviewPolicy
  include Azu::Policy(Review)

  # A person approves, and never their own review.
  def approve? : Bool
    human? && record.author_id != principal.id
  end
end
```

`Azu::Policy` has the private helpers `agent?` and `human?`, which ask the principal.

The [Azu CLI](https://azutoolkit.org/docs/cli/generators/agents) writes this for an app where people sign in: `azu generate agents` adds a page where
each person creates and revokes agents of their own, a table with the digests of their tokens, and the gate.

## See also

- [Identify AI agents](../../how-to/middleware/identify-agents.md)
- [Authentication and authorization](auth.md)
- [MCP tools](mcp.md)
