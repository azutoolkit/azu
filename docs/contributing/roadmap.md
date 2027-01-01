---
description: What is implemented and what is pending in Azu and the rest of the toolkit, and where contributions help most.
---

# Development roadmap

This page says what is implemented and what is pending, for Azu and for the projects around it. The pending
items are directions, not promises: there are no dates, and no API on this page exists unless the project's
reference documents it.

## Where Azu stands

Azu is at 1.x. [Everything in the box](../explanation/features.md) describes each part, and
[Breaking changes](../reference/breaking-changes.md) lists what changed in each release. What has shipped:

### Core

- `Azu::App` is an application as a value (configuration plus router), with `routes` and `mount`; `include Azu`
  is the single-app facade over it. See [App](../reference/api/app.md).
- Routing runs on an in-house segment tree that `App#start` freezes. See [Router](../reference/api/router.md).
- An endpoint answers `422` itself when its request contract fails validation, before `call` runs.
- Content negotiation, streaming responses and server-sent events. See
  [Content negotiation](../reference/api/content-negotiation.md) and [Streaming](../reference/api/streaming.md).
- A default handler stack (`RequestId`, `Logger`, `Rescuer`, `SecurityHeaders`, `Static`), graceful shutdown
  (`config.shutdown_timeout`) and boot checks that stop a misconfigured app before it binds.
- `require "azu"` starts nothing; `Azu.setup_logging` is explicit. [Azu::Env](../reference/configuration/env.md)
  loads `.env` files and reads secrets.
- An OpenAPI 3.1 document generated from the endpoint contracts. See [OpenAPI](../reference/api/openapi.md).
- Templates are preloaded outside development, and a syntax error fails the boot.
- [Declared infrastructure](../reference/configuration/infrastructure.md) (`Azu.infrastructure`) and the application's own
  [tasks](../reference/api/tasks.md).
- Several processes on one port, or several server threads (`config.threads`). See
  [Scale horizontally](../how-to/deployment/scale-horizontally.md).

### Real-time

- WebSocket channels with one writer per connection and typed messages. See [Channel](../reference/api/channel.md).
- [Presence](../reference/api/presence.md) across nodes, and one Redis pool shared by cache, pub/sub and
  presence ([Redis](../reference/api/redis.md)).
- Spark live components. See [Spark live views](../explanation/spark-live-views.md).

### Security and identity

- Principals, access requirements (roles, scopes, MFA), policies and DPoP-bound tokens. See
  [Authentication and authorization](../reference/api/auth.md).
- CSRF by `Origin`/`Referer`, `config.trusted_proxies`, and throttling with memory and Redis stores.

### AI agents

- Agent identity: `Azu::Auth::Agent`, `humans_only!`, `require_delegation` and `Handler::AgentGate`. See
  [Agents](../reference/api/agents.md).
- Endpoints as MCP tools (`mcp_tool`), with long calls as tasks, for clients of protocol 2026-07-28 and of the
  versions before it. See [MCP tools](../reference/api/mcp.md).
- `Azu::Structured` reads model output and webhooks into a request contract. See
  [Structured input](../reference/api/structured.md).
- Durable runs on JoobQ workflows, with approvals; `Runs.memo` keeps a step's answer for its retries. See
  [Runs](../reference/api/runs.md).
- `Azu::LLM.call` accounts for each model call by the prompt's digest, never its text, and replays its answer in a
  retried step. See [LLM calls](../reference/api/llm.md).
- `Azu::AI` asks Claude, OpenAI, Gemini, Grok or a model server of your own, with answers typed by a request contract,
  or streamed to the page as they are written. `Azu::AI::Assistant` lets the model use the app's own endpoints for the
  signed-in person, within limits, and waits for the person's yes. See [AI](../reference/api/ai.md).
- Model checks that read the durable runs and the routes' access rules without running them: a wait with no
  timeout, a missing compensation, a write an agent can make for no person. See [Verify](../reference/api/verify.md).
- A reference app, expense approvals, walked through in
  [Build an agentic app](../tutorials/build-an-agentic-app.md).

### Opt-in subsystems

Each loads with its own `require`, so `require "azu"` alone pays nothing for it:

- [Mail](../reference/api/mail.md), and [inbound mail](../reference/api/mailbox.md) routed to mailbox classes.
- [Storage](../reference/api/storage.md) for files on disk, S3 or Google Cloud Storage, with attachments for CQL models,
  direct uploads, image variants and previews.
- [Vite](../reference/templates/vite.md), [Inertia](../reference/api/inertia.md)
  and [Feature flags](../reference/api/features.md).
- The [CQL bridge](../reference/api/cql-bridge.md) and the [JoobQ bridge](../reference/api/joobq-bridge.md).
- [HTTP/2](../how-to/deployment/enable-http2.md), and experimental [HTTP/3](../how-to/deployment/enable-http3.md).
- [Native apps](../reference/api/native.md) (experimental): the application in a desktop window on macOS and Linux.
- [Runtime contracts](../reference/api/contracts.md) (`expects`, `ensures`, `invariant`), their lock file, and
  property cases built from a request contract's `validate` rules (`Contract.check`).

### Testing and debugging

- A test client for endpoints, sessions and WebSockets. See [Testing](../reference/api/testing.md).
- Deterministic simulation: one seed drives the clock, randomness and scheduling, with SQLite, PostgreSQL and
  JoobQ support. See [Simulation](../reference/api/sim.md).
- The [Flight Recorder](../reference/api/flight-recorder.md) writes a replay bundle when a request raises.
- The dev dashboard (requests with their traces, errors, a map of the app, database, jobs, mail, storage and features;
  a REST client, a CQL runner and the app's tasks) and a development exception page. See
  [Dev tools](../reference/dev/azu-dev.md).
- The [remote dashboard](../reference/dev/remote-dashboard.md): the dashboard of a deployed app, read-only, for listed
  people.

### Project

- The website and a docs portal for the whole toolkit at [azutoolkit.org](https://azutoolkit.org/).
- Every green push to `master` that changed code is a release (see [Release process](#release-process)).

## Across the toolkit

Azu is one of several projects, and each keeps its own record of what it has. This section sums them up: what is
implemented, what is pending, and the page in each project that holds the detail. Pending means the project
says so itself and its code agrees.

### CQL

- **Implemented:** a native PostgreSQL driver (pool, statement cache, pipelining, `COPY`, `LISTEN`/`NOTIFY`);
  SQLite, PostgreSQL, MySQL and CockroachDB dialects; transactions with savepoints and isolation levels;
  read and write roles (`connected_to`); sharding; reversible migrations; composite primary keys; associations
  with `through`, autosave and preloading; bulk writes; caching and query telemetry.
- **Pending:** more validations and callbacks (`validates_associated`, `save(validate: false)`,
  `after_initialize`); raw SQL helpers (`find_by_sql`, `sanitize_sql`); `destroy!` and `delegated_type`;
  balancing across several replicas and failover; resharding; attribute encryption; record `lock!` and
  `with_lock`; fixtures.
- **Detail:** [ActiveRecord parity](https://azutoolkit.org/docs/cql/reference/parity), feature by feature.

### JoobQ

- **Implemented:** typed jobs, retries, dead letters and redrive, delayed and cron schedules, the management
  API and sealed fields. With `require "joobq/pro"`: workflows with signals, timers, child workflows and sagas,
  schedules with backfill, build ids, a cross-process rate limiter, metrics with alert rules, and workflow
  namespaces.
- **Preview** (shipped, may still change): the Delivery runtime, durable batches and unique jobs, the typed
  workflow DSL, and lifecycle controls.
- **Pending:** dynamic fan-out (`for_each`), rate limits on workflows and activities, an HTTP route for
  Prometheus (the renderer exists), webhook delivery for alerts (the handler only logs), and job priorities.
- **Detail:** [Feature matrix](https://azutoolkit.org/docs/joobq/reference/feature-matrix).

### Authly

- **Implemented:** the OAuth 2.0 and OpenID Connect grants with PKCE, pushed authorization requests, mutual
  TLS and DPoP, with server nonces and codes bound to a key (`dpop_jkt`); resource indicators; token exchange for
  delegation to agents; dynamic client registration and the device flow; social sign-in; key rotation and JWKS.
- **Detail:** [FAPI and advanced security](https://azutoolkit.org/docs/authly/how-to/fapi-and-advanced-security).

### Session

- **Implemented:** cookie, memory, Redis and clustered stores; encryption and signing; a circuit breaker and
  retries; compression; binding a session to its client.
- **Pending:** stores backed by a SQL database, and audit logging.

### Azu CLI

- **Implemented:** `azu new`, the generators with preview and `azu undo`, `azu dev` and its terminal dashboard,
  the database, jobs and session commands, `azu verify` with the contract lock, `azu runs:*`, `azu context`
  and `azu agents:init`, and `--json` on every command that runs to an end.
- **Pending:** in the `azu dev` dashboard, a Spark tab, opening a file in the editor, an SVG snapshot and a
  command palette.
- **Detail:** the [command reference](https://azutoolkit.org/docs/cli/) and the
  [terminal UI design](https://github.com/azutoolkit/azu_cli/blob/master/design/terminal-ui.md).

### Azu Toolkit MCP server

- **Implemented:** forty tools over stdio: version-matched docs and source, compiler evidence, generators as
  reviewed plans, builds and tests, telemetry of the running app, and operations that need approval. The APIs
  it needs in CQL and JoobQ are released.
- **Pending:** a tagged release (it is a preview, installed from source); validation against the current Azu
  and CQL releases, in editor clients and on production infrastructure; reviewed migrations for MySQL and
  CockroachDB.
- **Detail:** [Validation and limitations](https://github.com/azutoolkit/mcp/blob/main/docs/validation.md).

### AI skills

- **Implemented:** fifteen skills, with installers for Claude Code, Codex, Cursor, Windsurf and Copilot. They
  cover agent identity, contracts, durable runs, MCP tasks, model checks and simulation, and one of them builds an
  agentic app.

### Vintage

Vintage is an application built with the toolkit, not a library.

- **Implemented:** risk tags per change, organization and repository policies, the landing queue, pull
  requests kept in step with reviews, thirteen agent tools over `azu/mcp`, proof-carrying changes and the landing
  simulation.
- **Pending:** a strict Content-Security-Policy; proofs declared by people (only agents declare them); sign-in
  attempts counted across processes; MCP batch requests.
- **Detail:** [Security](https://azutoolkit.org/docs/vintage/explanation/security).

## Directions

These are areas where work is wanted. Open an issue in the project's repository before starting anything large.

### Azu

- Resolve template paths relative to the application, not the working directory.
- Better compile-time error messages from the endpoint and contract macros.
- Measure before optimizing: [Performance Design](../explanation/architecture/performance-design.md) explains
  how the numbers on that page were taken.

### The rest of the toolkit

The pending items under [Across the toolkit](#across-the-toolkit) are the directions for each project. The ones
that most affect an Azu application:

- CQL: the validation and callback gaps, which a generated model meets first.
- JoobQ: settling the preview features, since `azu/runs` builds on its workflows.
- The MCP server: a first tagged release.

### Suggestions

Nobody has decided these; they are gaps noticed while comparing the projects:

- CLI generators for an endpoint that is an MCP tool, for a durable run and for a policy.
- Schema declares Crystal 0.35 as its floor, while the rest of the toolkit starts at 1.22.1.
- Session has no changelog.
- CQL's parity page names roadmap phases that no page defines.
- Vintage could move its long agent work onto `azu/runs`.

### Possible additions

Ideas that have been discussed but have no design or code yet: GraphQL support, service discovery helpers,
event sourcing helpers. They would live in separate shards where possible, so the core stays small.

## Release process

Every push to `master` that changed code and passes every job is a release: the `release` job of
[`.github/workflows/crystal.yml`](https://github.com/azutoolkit/azu/blob/master/.github/workflows/crystal.yml)
commits the new version to `shard.yml`, tags that commit `v<version>` and publishes a GitHub release. The bump is
a patch unless a commit message since the last tag contains `(MINOR)` or `(MAJOR)`; do not change the version in
`shard.yml` by hand. Anything that breaks an API is listed in [Breaking Changes](../reference/breaking-changes.md)
with a migration.

## Where to start

Good first contributions are listed on the GitHub issue tracker. Typical ones:

- Add or fix a specification in `spec/` for behaviour that is not covered yet.
- Fix a documentation page whose snippet no longer compiles (run `scripts/check_docs.cr` on it).
- Improve an error message.

## Next steps

- [Development Setup](setup.md) - Set up your development environment
- [Code Standards](standards.md) - Learn coding guidelines
