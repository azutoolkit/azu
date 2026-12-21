---
description: Where Azu is heading and where contributions help most.
---

# Development roadmap

This page lists directions, not promises: there are
no dates, and no API on this page exists unless the [API reference](../reference/api/app.md) documents it.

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
- Endpoints as MCP tools (`mcp_tool`), with long calls as tasks. See [MCP tools](../reference/api/mcp.md).
- `Azu::Structured` reads model output and webhooks into a request contract. See
  [Structured input](../reference/api/structured.md).
- Durable runs on JoobQ workflows, with approvals. See [Runs](../reference/api/runs.md).

### Opt-in subsystems

Each loads with its own `require`, so `require "azu"` alone pays nothing for it:

- [Mail](../reference/api/mail.md), [Vite](../reference/templates/vite.md), [Inertia](../reference/api/inertia.md)
  and [Feature flags](../reference/api/features.md).
- The [CQL bridge](../reference/api/cql-bridge.md) and the [JoobQ bridge](../reference/api/joobq-bridge.md).
- Runtime [Contracts](../reference/api/contracts.md) (`expects`, `ensures`, `invariant`) and their lock file.

### Testing and debugging

- A test client for endpoints, sessions and WebSockets. See [Testing](../reference/api/testing.md).
- Deterministic simulation: one seed drives the clock, randomness and scheduling, with SQLite, PostgreSQL and
  JoobQ support. See [Simulation](../reference/api/sim.md).
- The [Flight Recorder](../reference/api/flight-recorder.md) writes a replay bundle when a request raises.
- The dev dashboard (errors, database, jobs, mail, features and the handler pipeline) and a development
  exception page. See [Dev tools](../reference/dev/azu-dev.md).

### Project

- The website and a docs portal for the whole toolkit at [azutoolkit.org](https://azutoolkit.org/).
- Every green push to `master` that changed code is a release (see [Release process](#release-process)).

## Directions

These are areas where work is wanted. Open an issue before starting anything large.

### Correctness and performance

- Resolve template paths relative to the application, not the working directory.
- Measure before optimizing: [Performance Design](../explanation/architecture/performance-design.md) explains
  how the numbers on that page were taken.

### Developer experience

- Better compile-time error messages from the endpoint and contract macros.
- More generator support in the [Azu CLI](https://github.com/azutoolkit/azu_cli).

### Possible additions

Ideas that have been discussed but have no design or code yet: GraphQL support, service discovery helpers,
event sourcing helpers. They would live in separate shards where possible, so the core stays small.

## Release process

Every push to `master` whose `test` job passes is a release: the `release` job of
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
