---
description: What Azu ships today, grouped by what you are trying to do, with a link to the guide or reference for each.
---

# Everything in the box

A feature marked **opt-in** needs its own `require`; `require "azu"` alone does not load it. [Breaking changes](../reference/breaking-changes.md) are listed per release.

## Routing and endpoints

- **Typed endpoints.** `Endpoint(Request, Response)` declares what a route accepts and returns, and the compiler holds you to it. [Endpoint](../reference/api/endpoint.md), [Create an endpoint](../how-to/endpoints/create-endpoint.md).
- **Segment-tree router.** Static, `:param` and `*wildcard` segments, `scope` for prefixes, `HEAD` registered with every `GET`, `OPTIONS` answered with an `Allow` header, and `_method` overrides for HTML forms. [Router](../reference/api/router.md).
- **Mounting.** `mount` serves another app below a prefix, and `Endpoint.path` builds links that include it. [Mount an app under a prefix](../how-to/apps/mount-an-app.md), [Router](../reference/api/router.md#mounting-another-app).
- **Apps as values.** `Azu::App.new` gives you an app with its own configuration, router and handlers, so several can live in one process. `include Azu` is the one-app shortcut over the same class. [App](../reference/api/app.md).
- **Generated link and form helpers.** Each endpoint gets `link_to_*`, `form_for_*` and `button_to_delete_*` template helpers that use its real path. [Template helpers](../reference/templates/helpers.md#type-safe-endpoint-helpers).

## Request contracts and validation

- **Request contracts.** A struct that includes `Azu::Request` is built from the path, query string, form or JSON body, and validated before your endpoint runs. [Request](../reference/api/request.md).
- **Validation rules.** `presence`, `required`, `size`, `match`, `in`, `exclude`, `eq`, `gt`, `gte`, `lt` and `lte`, with custom messages. [Validate requests](../how-to/validation/validate-requests.md).
- **Runtime contracts (opt-in: `azu/contract`).** `expects`, `ensures` and `invariant` state what a method promises, and every call checks it. `Contract.check` tests an endpoint with cases made from its request's `validate` rules, and a lockfile pins the text of every promise. [Runtime contracts](../reference/api/contracts.md), [Guard behavior with contracts](../how-to/testing/guard-behavior-with-contracts.md).
- **Problem documents.** The endpoint answers a failed contract with `422` and the failing fields, as RFC 7807 JSON when the request accepts JSON. [Handle validation errors](../how-to/validation/handle-validation-errors.md).
- **Parameters and uploads.** Typed access to route, query and body parameters, and multipart uploads with size limits. [Handle parameters](../how-to/endpoints/handle-parameters.md), [Handle file uploads](../how-to/file-handling/handle-file-uploads.md).

## Responses and errors

- **Response objects.** A response type turns your data into the body, and `Response::Empty` covers redirects and no-content answers. [Response](../reference/api/response.md).
- **Content negotiation.** One endpoint can answer JSON, HTML, XML or text, chosen from the `Accept` header, with `406` when nothing fits. Negotiated responses carry `Vary: Accept` so shared caches stay correct. [Content negotiation](../reference/api/content-negotiation.md).
- **Streaming and server-sent events.** Stream a body or push events to a browser. [Streaming and SSE](../reference/api/streaming.md).
- **Error classes and error pages.** `Response::Error` subclasses map to status codes, `Handler::Rescuer` turns exceptions into JSON, text or HTML answers, and internal details stay out of production responses. [Error types](../reference/errors/error-types.md), [Handle errors gracefully](../how-to/errors/handle-errors-gracefully.md).

## Real-time

- **WebSocket channels.** `Azu::Channel` classes with connect, message and close callbacks, limits on message size and origin. `Channel::Messages` gives each message type a validated contract, as endpoints have. [Channel](../reference/api/channel.md), [Create a WebSocket channel](../how-to/real-time/create-websocket-channel.md).
- **Pub/sub.** `Azu::PubSub` broadcasts to topics in memory, or through Redis across processes. [Broadcast messages](../how-to/real-time/broadcast-messages.md), [Real-time across processes](../how-to/deployment/scale-horizontally.md#real-time-across-processes).
- **Presence.** Track who is in a topic across nodes and subscribe to joins and leaves. [Presence](../reference/api/presence.md).
- **Spark live views.** Server-rendered Spark components (`Azu::Spark::Component`) with `prop`, `state` and `event def`; the browser sends events over a WebSocket and gets back only the HTML that changed, with reconnect and rehydration. [Build a live component](../how-to/real-time/build-live-component.md), [Spark live views](spark-live-views.md), [Spark client](../reference/spark-client.md).
- **Spark security and limits.** A component can only be joined with a signed, expiring token (`SPARK_SECRET` is required in production and staging), reconnect snapshots are signed and size limited, and each connection has an event rate limiter and a frame size limit. [Spark live views](spark-live-views.md#security-model).
- **TCP_NODELAY on WebSockets.** Upgraded sockets send small frames at once instead of waiting for a delayed ACK; switch it off with `WEBSOCKET_TCP_NODELAY=false`. [Options](../reference/configuration/options.md), [Understanding real-time](concepts/real-time.md).

## Templates and helpers

- **Jinja templates.** Crinja renders `.jinja` templates; outside development they are preloaded (read and parsed once) at boot, so a syntax error stops startup, and in development they reload on change. [Render HTML templates](../how-to/templates/render-html-templates.md), [Enable hot reload](../how-to/templates/enable-hot-reload.md), [Template engine](../reference/templates/engine.md).
- **Built-in helpers.** Forms with CSRF fields, links, assets, dates, numbers and HTML filters; register your own with `Azu::Helpers.filter` and `.function`. [Template helpers](../reference/templates/helpers.md).
- **Vite (opt-in: `azu/vite`).** `vite_tags` loads scripts and styles from the Vite dev server, with hot module replacement, in development and from the build's manifest elsewhere; a deploy without the entries it declares refuses to boot. [Vite](../reference/templates/vite.md), [Use Vite](../how-to/templates/use-vite.md).
- **Inertia (opt-in: `azu/inertia`).** Endpoints answer with a JavaScript page component and typed props; the handler covers asset versions, redirects and partial reloads, and a failed request contract comes back to the form as `props.errors`. [Inertia](../reference/api/inertia.md), [Build Inertia pages](../how-to/endpoints/build-inertia-pages.md).
- **Native apps (opt-in: `azu/native`, experimental).** The same application runs in a desktop window on macOS and Linux: a shell in `native/shell` passes the window's requests to it over a private Unix socket, and no network port is opened. Terminals, dialogs, notifications, menus, a tray icon, global shortcuts, the keychain and signed updates are Crystal calls. [Native apps](../reference/api/native.md).
- **Internationalization.** `t` and `l` helpers over YAML locale files, and `Handler::Locale` to pick the locale from `Accept-Language`. [i18n helpers](../reference/templates/helpers.md#i18n-helpers).
- **Markup components.** `Azu::Component` and the `Azu::Markup` DSL write static HTML in plain Crystal (live, stateful ones are Spark components). [Component](../reference/api/component.md).

## Background jobs

Azu ships the bridge; the queue is [JoobQ](https://github.com/azutoolkit/joobq). Everything tagged JoobQ below ships in that one MIT-licensed shard and loads with `require "joobq/pro"`. JoobQUI, a console you host yourself, is a separate application that builds on it, free and MIT licensed too.

- **JoobQ bridge.** `require "azu/joobq"`: a job carries the id of the request that enqueued it and runs under it, `Azu::Jobs.enqueue_later` holds a job until the response is a success, and the exception page lists the jobs a failing request enqueued. [JoobQ bridge](../reference/api/joobq-bridge.md).
- **Durable workflows (JoobQ).** JoobQ runs several steps as one unit: activities in sequence or in `parallel`, signals, queries, updates, timers and child workflows. Every state change is kept as history in Redis, so a run continues after a worker crashes or is redeployed. [Workflows and sagas](https://azutoolkit.org/docs/joobq/explanation/durable-workflows), [Build and run workflows](https://azutoolkit.org/docs/joobq/how-to/build-and-run-workflows).
- **Sagas and lifecycle controls (JoobQ).** A step can name a compensating activity; when the workflow fails, is cancelled or times out, the compensations run newest first. A run can be cancelled, terminated, or have one failed step retried, and cancellation scopes and continue-as-new keep long runs manageable. [Compensate with a saga](https://azutoolkit.org/docs/joobq/how-to/sagas-and-compensation), [Lifecycle controls](https://azutoolkit.org/docs/joobq/reference/workflow-lifecycle-controls).
- **Workflow schedules and build ids (JoobQ).** Start workflows on a schedule with an overlap policy, catch-up and a time zone, and pin runs to a worker build id so a deploy does not change the code under a run that already started. [Workflow schedules and builds](https://azutoolkit.org/docs/joobq/reference/pro-api), [Operate and upgrade](https://azutoolkit.org/docs/joobq/how-to/operate-and-upgrade).
- **Rate limits across processes (JoobQ).** A queue's throttle counts inside one process; `RateLimiter` limits how often a job class starts across every worker process, which is what protects a shared API. [Rate-limit a job class](https://azutoolkit.org/docs/joobq/how-to/rate-limit-a-job-class), [Rate limiting and throttling](https://azutoolkit.org/docs/joobq/explanation/rate-limiting-and-throttling).
- **Batches and unique jobs (JoobQ).** Durable batches group jobs and track them as one, and unique admission refuses a second job with the same identity. Both are a preview. [Batches and unique jobs](https://azutoolkit.org/docs/joobq/explanation/distributed-coordination).
- **Metrics and alert rules (JoobQ).** Run-time percentiles, the `/joobq/metrics`, `/joobq/percentiles` and `/joobq/alerts` routes on JoobQ's management API, and alert rules that write to the log. [Live observability and metrics](https://azutoolkit.org/docs/joobq/explanation/metrics-and-observability).
- **Operator console (JoobQUI).** JoobQUI is a separate, free console (MIT) that you host next to your Redis: queues, jobs, workers and dead letters in the browser, live. Pause, resume or clear a queue, set its concurrency, and list, redrive, purge or export dead letters as CSV or JSON. [JoobQUI](https://azutoolkit.org/docs/joobqui/), [Install JoobQUI](https://azutoolkit.org/docs/joobqui/quickstart).
- **Workflow runs in the console (JoobQUI).** Each workflow run with its history and graph; signal, query or update a run, cancel or terminate it, retry one step, and create, trigger or backfill workflow schedules. [Feature matrix](https://azutoolkit.org/docs/joobq/reference/feature-matrix#workflows).
- **Roles, sign-in and audit (JoobQUI).** Viewer, operator and admin roles, API tokens, TOTP two-factor, OIDC single sign-on and an audit log; payload keys that look like secrets are masked wherever a payload is shown. [Feature matrix](https://azutoolkit.org/docs/joobq/reference/feature-matrix#operations-and-security).
- **Prometheus and alert channels (JoobQUI).** A `/metrics` endpoint for Prometheus with job duration histograms, charts, and alert rules with acknowledgement that notify by email, Slack, PagerDuty or a signed webhook. [Live observability and metrics](https://azutoolkit.org/docs/joobq/explanation/metrics-and-observability).
- **Workers in other languages (JoobQUI).** The SDK gateway lets workers in Python, TypeScript, Ruby, Go, Rust, Java, PHP, .NET and Elixir share queues with your Crystal workers. [JoobQ SDKs](https://azutoolkit.org/docs/joobqui/develop/).

## Mail

- **Mailers (opt-in: `azu/mail`).** `Azu::Mailer` renders an email's HTML and text bodies from Jinja templates; `Azu::Mail::Message` writes the MIME document, attachments and inline images included, and refuses addresses and headers that would inject recipients. [Mail](../reference/api/mail.md), [Send email](../how-to/mail/send-email.md).
- **Transports.** SMTP with required TLS and verified certificates, the HTTP APIs of Postmark, Resend, SendGrid and Amazon SES, a log transport or `.eml` files for development and an in-memory one for specs (`Azu::Mail.deliveries`, `assert_emails`). A production app without a real transport refuses to boot. [Mail](../reference/api/mail.md#transports).
- **Previews.** `Azu::Mail::Preview` classes show each mail with example data in the dev dashboard. [Mail](../reference/api/mail.md)
- **Queued delivery.** With JoobQ, `deliver_later` stores the rendered message in a job and enqueues it once the response is a success, or later (`in: 5.minutes`). [Mail](../reference/api/mail.md#queued-delivery).

## Files

- **Storage services (opt-in: `azu/storage`).** One interface over a directory, Amazon S3, Cloudflare R2, MinIO, Google Cloud Storage and mirrors of them, chosen by `STORAGE_URL`. Files stream in chunks, long ones in parts, and a checksum that does not match keeps nothing. No SDK and no extra shard. `azu/storage/cql` adds a row for every file, in step with the transaction, and `has_one_attached` and `has_many_attached` for CQL models. `Azu::Storage.app` serves the files at signed addresses, with ranges, and `azu/storage/joobq` deletes and mirrors them in jobs. [Storage](../reference/api/storage.md), [Storage records](../reference/api/storage-records.md), [Attach files to records](../how-to/file-handling/attach-files.md), [Serve kept files](../how-to/file-handling/serve-files.md), [Delete and copy files in jobs](../how-to/file-handling/storage-jobs.md), [Keep files on disk, S3 or Google Cloud Storage](../how-to/file-handling/store-files.md).

## Security

- **Authentication, roles and policies.** Bearer, JWT and Authly authenticators; roles, permissions and MFA declared per route; `Azu::Policy` structs for what a caller may do with one record, checked by the compiler. [Authentication and authorization](../reference/api/auth.md).
- **CSRF protection.** Signed double-submit (the default), synchronizer-token and plain double-submit strategies; `CSRF_SECRET` is required in production. [Handler::CSRF](../reference/handlers/built-in.md#handlercsrf).
- **Security headers.** `Handler::SecurityHeaders` sets the common browser-side protections. [Handler::SecurityHeaders](../reference/handlers/built-in.md#handlersecurityheaders).
- **CORS.** No origin is granted anything until you list it. [Handler::CORS](../reference/handlers/built-in.md#handlercors).
- **Throttling.** `Handler::Throttle` limits requests per address; `Handler::IpSpoofing` answers `403` when `X-Client-IP` or `X-Real-IP` disagree with `X-Forwarded-For`. [Handler::Throttle](../reference/handlers/built-in.md#handlerthrottle), [Handler::IpSpoofing](../reference/handlers/built-in.md#handleripspoofing).
- **Sessions.** Azu reads sessions through `Azu::SessionAdapter`; the [session shard](https://github.com/azutoolkit/session) fills it. [Use sessions](../how-to/middleware/use-sessions.md).
- **Secrets.** `Azu::Env.secret` reads a secret from the environment, makes up a random one outside the strict environments (`production` and `staging` by default, `AZU_STRICT_ENVS` replaces the list) and refuses to boot without it inside them; `Azu::Env.require_at_boot` names the application's own, checked before the server binds. [Azu::Env](../reference/configuration/env.md).

## Performance and operations

- **Caching.** `Azu.cache` with memory, Redis and null stores, TTLs and hit metrics. [Cache](../reference/api/cache.md), [Set up a memory cache](../how-to/caching/setup-memory-cache.md), [Set up a Redis cache](../how-to/caching/setup-redis-cache.md).
- **Shared Redis.** One pool, configuration and retry policy serve the cache, pub/sub and presence. [Redis](../reference/api/redis.md).
- **Static files.** `Handler::Static` with `except:` and `mime_types:`, byte ranges, weak `ETag`s with `304` answers, and long cache lifetimes for fingerprinted names. [Handler::Static](../reference/handlers/built-in.md#handlerstatic).
- **Compression and health checks.** `Handler::Compression` for gzip and deflate; `Handler::HealthCheck` answers `/health` for load balancers. [Handler::Compression](../reference/handlers/built-in.md#handlercompression), [Handler::HealthCheck](../reference/handlers/built-in.md#handlerhealthcheck).
- **Request ids and logging.** Every request gets an id that follows it into logs and error bodies; logging is structured and asynchronous, with `Handler::Logger` or the smaller `Handler::SimpleLogger`. [Add logging](../how-to/middleware/add-logging.md), [Handler::RequestId](../reference/handlers/built-in.md#handlerrequestid), [Handler::SimpleLogger](../reference/handlers/built-in.md#handlersimplelogger).
- **Graceful shutdown.** On SIGINT or SIGTERM Azu refuses new requests, closes WebSockets with a close frame and waits for requests in flight. [Shut down gracefully](../how-to/deployment/graceful-shutdown.md).
- **Instrumentation.** `Azu::Instrumentation` is the hook that metrics and APM code plug into; without a subscriber it costs a nil check. [Performance design](architecture/performance-design.md).
- **Injectable clock.** `Azu::Clock` drives every TTL and window, so specs advance time instead of sleeping. [Testing reference](../reference/api/testing.md).
- **Benchmark suite.** Reproducible scenarios measured against a hand-written `HTTP::Server`, with every snapshot kept. [benchmark/README.md](https://github.com/azutoolkit/azu/blob/master/benchmark/README.md).
- **Feature flags (opt-in: `azu/features`).** Flags defined in code and switched at runtime for everyone, one account or a percentage, from memory or Redis; `FEATURE_<NAME>` overrides them, `require_feature` gates an endpoint and `feature()` a template. [Feature flags](../reference/api/features.md), [Use feature flags](../how-to/deployment/use-feature-flags.md).

## Developer experience

- **Project generator.** The [Azu CLI](https://github.com/azutoolkit/azu_cli) creates projects and generates models, scaffolds, endpoints, channels and authentication, and has `azu dev`, `azu routes` and `azu doctor`. It is a separate tool. [Get started in 5 minutes](https://github.com/azutoolkit/azu#get-started-in-5-minutes).
- **Dev dashboard (opt-in: `azu/dev`).** Routes, configuration, logs, request timings, cache and component metrics in the browser, in development only. [Getting started](../tutorials/getting-started.md#5-the-development-dashboard), [Performance design](architecture/performance-design.md).
- **SQL and N+1 insight (opt-in: `azu/cql`).** Every CQL query is tied to the request that ran it, with slow-query and N+1 detection in the dashboard, which also shows the rows of each table and has an SQL editor that checks a statement as you type it. [CQL bridge](../reference/api/cql-bridge.md), [Database dashboard](../reference/database-dashboard.md).
- **Test client (opt-in: `azu/testing`).** Sends requests through the real handler chain and router, without a socket, and drives WebSockets and Spark components. [Testing](../reference/api/testing.md), [Test endpoints](../how-to/testing/test-endpoints.md), [Test WebSockets](../how-to/testing/test-websockets.md).
- **Deterministic simulation (opt-in: `azu/sim`, built with `-Dazu_sim`).** The whole app runs in seeded universes: virtual time, seeded randomness and fiber order, fault injection, invariants checked after every step. A failure is a seed that replays the same timeline; the binary serves itself to coding agents as MCP tools. [Deterministic simulation](simulation.md), [Simulate your app](../how-to/testing/simulate-your-app.md), [Simulation](../reference/api/sim.md).
- **Flight Recorder (opt-in: `azu/flight_recorder`).** A ring buffer of scrubbed requests and job triggers, written out as a Replay Bundle when a request fails, for the simulator to replay. [Flight Recorder](../reference/api/flight-recorder.md).
- **OpenAPI.** An OpenAPI 3.1 document generated from your contracts, served by `Azu::OpenAPI::Handler`, with an optional HTML reference page. [OpenAPI](../reference/api/openapi.md).
- **MCP tools (opt-in: `azu/mcp`).** `mcp_tool` offers an endpoint to AI agents as a Model Context Protocol tool. Its arguments are the request contract and its `validate` rules, and each call goes through the router with the caller's permissions. `confirm: true` asks for a person's approval first. Clients of protocol 2026-07-28 and earlier ones use the same path. [MCP tools](../reference/api/mcp.md), [Work with coding agents](../how-to/ai/work-with-coding-agents.md).
- **Asking a model (opt-in: `azu/ai`).** `Azu::AI.ask` asks Claude, OpenAI, Gemini, Grok or a model server of your own. An answer can be a request contract, checked by its `validate` rules and sent back once when it breaks one. `AI.stream` shows an answer while it is written, in an event stream or a Spark component, and stops the call when the reader leaves. Calls are counted, busy providers are asked again, and specs use a fake. [AI](../reference/api/ai.md).
- **A model that uses your app (opt-in: `azu/ai/assistant`).** `Azu::AI::Assistant` gives a model the `mcp_tool` endpoints you name, for the signed-in person and with no more rights than the person has. It stops for a person's yes where a tool needs one, and at limits on steps, calls, tokens and time. [Let a model use your app](../how-to/real-time/let-a-model-use-your-app.md).
- **Agent identity.** An AI agent is a principal of its own, `Azu::Auth::Agent`: with a token the app gave it, checked by `Handler::AgentGate`, or acting for a person with a delegated token (RFC 8693 `act`). `humans_only!` keeps a route for people, and `require_delegation` lets an agent in only for a person who gave it the scopes. The rules apply over HTTP and MCP, and they appear in OpenAPI (`x-agent-access`) and in audit events. [Agents](../reference/api/agents.md), [Identify AI agents](../how-to/middleware/identify-agents.md).
- **Structured input.** `Azu::Structured.parse` reads a model's JSON output into a request contract and checks its rules, and `Azu::Structured.schema` gives the contract as JSON Schema. [Structured input](../reference/api/structured.md).
- **`.env` files.** `Azu::Env.load_all` loads `.env`, `.env.<environment>` and `.env.local`, and `Azu::Env` has typed accessors. `require "azu"` already loads `azu/env`, but configuration reads `PORT`, `HOST` and `CRYSTAL_ENV` when `azu` is required, so call it first, as generated apps do: `require "azu/env"`, `Azu::Env.load_all`, then `require "azu"`. [Azu::Env](../reference/configuration/env.md).
