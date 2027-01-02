# Azu Framework - Claude Code Development Guide

## Project Overview

Azu is a high-performance, type-safe web framework for Crystal that emphasizes developer productivity, compile-time safety, and real-time capabilities. It follows the "fast as C, slick as Ruby" philosophy.

**Type:** Web Framework (Library)
**Crystal Version:** 1.22.1+ (the oldest version CI tests; `shard.yml` declares the same floor)
**License:** MIT

## Quick Reference Commands

```bash
# Build
shards install              # Install dependencies
crystal build src/azu.cr --no-codegen  # Type-check the library (shard.yml has no targets, so `shards build` fails)
crystal build playground/example_app.cr  # Build example app

# Test
crystal spec                # Run all tests
scripts/run_specs.sh        # Run all tests as CI does: in three programs, the compiler gone before the specs run (16 GB is not enough for `crystal spec` on everything)
crystal spec spec/integration/  # Run integration tests only
crystal spec --tag focus    # Run focused tests
crystal spec -Dazu_sim spec/azu/sim  # Simulator specs (empty without the flag)

# Lint & Format
crystal tool format         # Format code
crystal tool format --check --exclude lib --exclude playground/lib --exclude website # Check formatting (CI)
crystal run lib/ameba/bin/ameba.cr -- ./src  # Static analysis, as CI's Lint step runs it

# Documentation
crystal docs src/azu.cr --output=bin/api-docs  # Generate API documentation (without --output it writes into docs/; bin/ is git-ignored; without the file it fails on the opt-in modules)

# Development
crystal run playground/example_app.cr  # Run example app
```

## Project Structure

```
src/azu/
├── (../azu.cr)         # src/azu.cr: the `Azu` module, the facade over `App.default`; requires the core
├── configuration.cr    # Azu::Configuration: every setting with its variable and boot checks; the configuration classes of the server limits, uploads, WebSockets, ... are here too
├── environment.cr      # Azu::Environment (`CRYSTAL_ENV`)
├── env.cr              # Azu::Env: `.env` loading, typed ENV accessors, `secret` (random outside the strict environments, error inside: production and staging by default, `AZU_STRICT_ENVS`), `require_at_boot` (names `App#start` checks before binding); standalone (`require "azu/env"`), no work at require time (`.env` files skip the CLI's denylist, i.e. LD_*/PATH/HOME/CRYSTAL_*/GIT_*/compiler and *FLAGS/proxy/cert/locale/TZ names, ... unless `unsafe: true`; `secret` warns once on the random fallback). Inside the app the rule is `Azu.strict_environment?` (CRYSTAL_ENV or `config.env`)
├── infrastructure.cr   # `Azu.infrastructure do database :main, url: "DATABASE_URL", engine: :postgres; redis ...; secret ... end`: a macro (literals only: Flint and the CLI read it from the source, so keep the three words and `url:`/`engine:`) into Infrastructure.resources; each variable goes to `Env.require_at_boot`, `check_boot!` refuses an address of another kind, catalog section `infrastructure`; docs/reference/configuration/infrastructure.md
├── clock.cr            # Azu::Clock: the time source for TTLs, windows and token lifetimes; Clock::Fake + `with_fake_clock` in specs
├── app.cr              # Azu::App: an app as a value (config + router + #start/#stop lifecycle), App.default wraps the global CONFIG; `include Azu` is the supported single-app facade over it. `start` runs `Configuration#check_boot` first (CRYSTAL_ENV unset on a public host, SSL_CERT xor SSL_KEY, WebSocket limits, `Env.required_at_boot`: BootError / MissingError before anything binds)
├── app_tasks.cr        # Azu::AppTasks: an app's tasks, like rake's (`task "users:seed", args:, needs:` in its module, `App#tasks`; `AppTasks.main(ARGV)` is the program `src/tasks.cr` and what `azu task` runs; exit 0/1/2); docs/reference/api/tasks.md
├── llm.cr              # Azu::LLM.call(model:, prompt:) { |call| }: runs the app's own model client, reports `Instrumentation::LLMEvent` (`on_llm`: model, prompt SHA-256 never its text, tokens, outcome ok/error/replayed; an error by class name only); inside a run step it goes through `Runs.memo`; docs/reference/api/llm.md
├── ai/                 # Opt-in model client (`require "azu/ai"`, entry point ai/ai.cr): `Azu::AI.ask(prompt)` -> Answer, `ask(T, prompt)` -> an Azu::Request (one correction, then `Structured::Invalid`), each request through `LLM.call`; anthropic.cr and chat_completions.cr are pure (request body, reading a reply), `AI.stream` (block, `Handle#stop`; events.cr: an EventStream; live.cr: a Spark component via `socket.start`, `Progress`), client.cr (`Client`, `Reader` for a stream), sse.cr, http.cr `Http` (a socket of its own per request, shut from outside to end it; retries, `retry-after`, one deadline, no redirects), schema.cr the strict JSON Schema (closed objects, rules as words, `UnsupportedSchema`), `config.ai` (`AI_PROVIDER`, `AI_MODEL`, `AI_API_KEY`, `AI_URL`; boot check in strict environments; Key never shows itself), testing.cr `AI.fake` (without one nothing is asked while specs run; it answers for every app); assistant.cr (`require "azu/ai/assistant"`, loads azu/mcp): `AI::Assistant.new(for:, tools:)` lets the model call the named `mcp_tool` endpoints as an `Auth::Agent` for the person (assistant/toolbox.cr, through `MCP::Invocation`), `ask`/`decide`/`resume` give a `Turn` (assistant/turn.cr, with `Limits`), `confirm` calls wait for `decide` (counted once in `config.ai.decisions`), assistant/state.cr is what `to_json` keeps: history is only added to, the provider's JSON goes back unchanged (`Message#raw`); docs/reference/api/ai.md
├── policy.cr           # Azu::Policy(Record): what a principal may do with one record; endpoints ask with the `authorize` / `allowed?` macros (handler/endpoint.cr); `agent?` / `human?` helpers
├── auth/               # Principal/Identity (from_claims), Agent (an AI agent; an RFC 8693 `act` claim makes one, `delegator` is the person), AgentToken (prefixed tokens, SHA-256 digests), Origin (shared by AgentGate and MCP::Handler), Access::Requirement (roles, scopes, MFA, `agents`/`delegation`: `humans_only!`, `require_delegation`, `agents_allowed!`, `c.auth.agents = :opt_in`), authenticators, DPoP (dpop.cr: `c.auth.authly(dpop_url:)` takes `Authorization: DPoP` with a proof, checked by Authly >= 2.3 or a `dpop_verifier`; a key-bound `cnf.jkt` token is never a bearer token). handler/agent_gate.cr guards the paths agents call (bearer token, Origin, per-agent and failed-token limits, JSON errors); docs/reference/api/agents.md
├── server_threads.cr   # `config.threads` above 1: `ThreadedServer` serves each connection on one of N `Fiber::ExecutionContext::Concurrent`s; `FiberThread` + `Azu.spawn_scoped(name, thread)` keep the fibers that use one socket on its thread (channel outbox, delayed abort)
├── routable.cr         # Azu::Routable: what the router dispatches to (endpoints, upgraders, plain handlers)
├── router.cr + router/ # Routing on an in-house segment tree (router/tree.cr); `App#start` freezes the routers
├── structured.cr       # Azu::Structured: JSON from outside (model output, webhooks) read into an Azu::Request and checked by its `validate` rules; `Structured.schema(T)` is its JSON Schema (OpenAPI.standalone, $defs)
├── contract/           # Opt-in runtime contracts (`require "azu/contract"`, entry point contract/contract.cr): `include Azu::Contract`, `expects`/`ensures(old:)`/`invariant` macros wrap each overload of the named instance method (`previous_def`; endpoints use `expects(:call)`: `requires` is the endpoint's access rule), Violation (500 `contract_violated`, counterexample in development and the log only), modes (`AZU_CONTRACTS`; `log`/`off` only in strict environments), Lock (entries for contracts, `validate` rules and the OpenAPI document, SHA-256 of the whitespace-collapsed text: what `azu.contracts.lock` holds), properties.cr (`Contract.properties(T, seed:)`: cases at the edges of a request's `validate` rules, labelled by `Structured.parse`), check.cr (`require "azu/contract/check"`, loads azu/testing: `Contract.check` sends them through the test client, an accepted case must not answer 5xx, a refused one must answer 400/422, failures shrunk); docs/reference/api/contracts.md
├── verify/             # Opt-in finite-model checks (`require "azu/verify"`, entry point verify/verify.cr; the annotations `Azu::Verified` and `Azu::Verify::Exempt` are core, in verified.cr): runs.ends/waits/compensation read `Runs.blueprints` definitions, access.admin_mfa/agent_writes/public_writes read each route's effective requirement; `Verify.exempt`, `Verify.rule`, `Verify.print` (the `AZU_VERIFY_JSON:` line azu verify's `models` step reads); nothing runs; docs/reference/api/verify.md
├── runs/               # Opt-in durable runs (`require "azu/runs"`, entry point runs/runs.cr; needs joobq ~> 0.9 and Redis): JoobQ Pro workflows (`require "joobq/pro"`) with `Runs.define` (the workflow DSL plus `approval`, approval.cr: a `wait_for` on `approval-<step>` and a `<step>-decision` step that fails the run on a no), Actor (who started it: search attributes `azu_actor`/`azu_agent`/`azu_delegator`/`azu_request`), Context (`Runs.current` in an activity; each attempt in a RequestContext and JobStore queue `runs`), `start`/`approve` (an agent never approves; `by:` is an Access::Requirement)/`status`/`list`/`cancel`/`wait`/`output` (visible to the actor, its delegator, `config.visible`), `worker`, Status (names, states, errors: no values), memo.cr (`Runs.memo(key) { }`: a step's answer kept per run, step and key in a Redis hash (`config.memo_ttl`), replayed on a retry); `Instrumentation.runs` (the 50 newest as `RunRow`s, the `runs` section of `azu dev`'s telemetry); not simulated; docs/reference/api/runs.md
├── mcp/                # Opt-in MCP tools (`require "azu/mcp"`, entry point mcp/mcp.cr): `mcp_tool` endpoint macro, Catalog (tools from routes, input/output schema from the OpenAPI contracts), Server (JSON-RPC: initialize, ping, tools/list, tools/call), envelope.cr + modern.cr (protocol 2026-07-28 on the same path: no handshake, each request's `_meta` and `Mcp-*` headers checked, `server/discover`, `on_client`), client_confirm.cr (`client_confirm`: a `confirm: true` call asks in the agent's client with a signed, single-use `requestState`, `MCP_SECRET`; no proof that a person agreed), Invocation (a call dispatched through the router with the caller's principal), Handler (Streamable HTTP POST, Origin check, `approval` for `confirm: true`), tasks.cr (`require "azu/mcp/tasks"`: `mcp_tool task: true` calls run as the azu/runs run `azu-mcp-call`, as a `Runs::Snapshot` of the caller, never its token; `tasks/get|result|cancel|list` bound to the caller, and the tasks extension of 2026-07-28 (`extension_task`: the server decides, `tasks/get` brings the result); `confirm: true` waits at the approval `confirm`); docs/reference/api/mcp.md
├── openapi/            # Azu::OpenAPI: OpenAPI 3.1 document from Endpoint contracts + Handler (docs/reference/api/openapi.md)
├── handler/endpoint.cr # Azu::Endpoint: type-safe request handlers; answers a broken contract and a `Response::Error` raised in `call` itself (`Rescuer` gets the rest)
├── declared_endpoints.cr  # The routes of the verb macros, kept until `App.default` reads its router
├── hygiene.cr          # `config.hygiene`: body size (413), content type (415), JSON body checks, strict request ids
├── server_limits.cr    # The connection limit and the clocks that end slow requests
├── error.cr + error_format.cr  # Azu::ErrorContext; how errors are written for JSON clients (`Problem`, `Envelope`, `Legacy`)
├── request.cr          # Request contracts with validation
├── response.cr         # Response objects & error classes
├── response/           # Negotiable (Accept), Stream, EventStream (SSE), NotAcceptable
├── negotiation.cr      # Accept parsing & format selection
├── channel.cr          # WebSocket channel handlers; `send` queues into channel/outbox.cr (one writer fiber per connection, `websocket.outbox_capacity`); `Channel::Messages` (channel/messages.cr) is the opt-in typed layer: `message "say", Say` reads `{type, payload, ref}` frames as `Azu::Request` contracts
├── presence.cr + presence/  # Azu::Presence: who is in a topic across nodes (Tracker, Store::Memory/Redis, Tracked channel module)
├── pub_sub.cr + pub_sub/  # Azu::PubSub: topics shared by channels and components (Memory, Redis)
├── session_adapter.cr  # Azu::SessionAdapter: how templates and CSRF read an app's session library
├── log_format.cr, log_text.cr, log_budget.cr  # Azu::AsyncLogging and the log format; text of a client made safe for a log line; a cap on lines per second
├── redaction.cr        # Azu::Redaction: what the dashboard's stores keep outside development
├── spark.cr            # Real-time component system
├── spark/client/azu_spark.js  # GENERATED minified Spark client; edit js/azu-spark.js, then `npm run build` in js/
├── component.cr + markup.cr  # Static markup components (`Azu::Component`) and the HTML DSL they share with Spark
├── cache.cr            # Multi-store caching (Memory/Redis)
├── redis.cr + redis/   # Azu::Redis: the one Redis pool/config/retry that cache, pubsub and presence share
├── params.cr           # Parameter extraction & uploads
├── handler/            # Middleware handlers; throttle/ holds Throttle::Store (Memory, Redis). Default stack: RequestId, Logger, Rescuer, SecurityHeaders (hsts :auto), Static; `start(handlers, defaults: true)` composes. CSRF checks Origin/Referer (CORS marks allowed origins on the request: `cors_allowed?`); `config.trusted_proxies` decides whose X-Forwarded-* are believed (TemplateContext, Throttle)
├── templates.cr        # Crinja template engine
├── instrumentation.cr  # The seam optional subsystems plug into: cache/component/exception hooks, prepare/finalize hooks, `on_mail`
├── exception_page.cr + exception_page/  # Development exception page: Report (frames, redacted request), triage hints (`ExceptionPage.hint`), panels (`ExceptionPage.on_panels`, core Database panel), page.cr/css/js; production uses templates/error.html
├── ui/                 # Markup widgets, status/format vocabulary, dashboard.css, theme_boot.js, icons.svg: shared by the dev dashboard and the exception page
├── query_store.cr      # Query/transaction telemetry + N+1 analysis (fed by azu/cql, read by the dashboard); `DatabaseAdapter` (the read-only door to the database: every statement goes through `SQLCheck` first)
├── sql_check.cr        # Azu::SQLCheck: a scanner of one SQL statement per dialect: refuses what could write, points at open quotes, parentheses and placeholders, blanks comments; no database asked
├── access_log.cr       # The request lines of a server with several threads: each `ThreadedServer::Worker` has a Lane, one fiber on the first thread passes them to `Log` in batches (a line at a time makes the threads wait for each other); flushed by `App#start` and `Azu.shutdown`, closed `at_exit` before `Log`
├── signed_token.cr     # Azu::SignedToken: HMAC tokens for one kind of use, expiring or not (Spark's tokens, storage addresses); byte_range.cr: `Range` headers (Static, storage)
├── request_context.cr  # Fiber-keyed current request for tagging SQL/logs
├── job_store.cr        # Azu::JobStore: recent background jobs (fed by azu/joobq, read by the exception page's Jobs panel, the dev dashboard's Jobs tab and Dev::Telemetry)
├── cloud/              # Shared by the opt-in modules that talk to a provider, loaded by them only: `Cloud::Http` (one streamed HTTPS request, deadline, no redirects), `Cloud::SigV4` (AWS signatures in a header or an address; specs use AWS's published examples), `Cloud::Credentials`, `Cloud::Goog4` + `GoogleAccount` (Google Cloud Storage's V4 signature), rsa.cr (RSA-SHA256 over LibCrypto; binds only functions `openssl_ext` does not declare, or an app with `jwt` stops compiling)
├── mail/               # Opt-in mail (`require "azu/mail"`): `Azu::Mailer` (Jinja bodies), Mail::Message (MIME, header-injection checks), Transport::Smtp/Log/File/Memory from `MAIL_URL`, provider APIs on `Transport::Api` (api.cr; postmark.cr, resend.cr, sendgrid.cr, ses.cr are each required by the app and register their `MAIL_URL` scheme), `config.mail` (strict environments refuse a transport that only records), `Azu::Mail.deliveries` in specs, testing.cr `assert_emails`, preview.cr `Mail::Preview` (listed through `Instrumentation.mail_previews`, shown by `Dev::MailPreviewPage`); mail/joobq.cr adds `deliver_later` + DeliveryJob; docs/reference/api/mail.md
├── storage/            # Opt-in files (`require "azu/storage"`, entry point storage/storage.cr): `Storage::Service` (upload/download/delete/exist?/url/url_for_direct_upload; keys checked by `Storage.check_key!`), service/disk.cr, memory.cr, mirror.cr (`later`, `sync`), object_store.cr (what S3 and GCS share: one part in memory, multipart, retries), s3.cr and gcs.cr (each required by the app), service/local.cr (disk and memory: addresses are paths of the app), serving.cr (`Storage.app`, mounted by the host and sharing its `config.storage`; tokens in `?token=`, which logs redact; `Server` answers 404 for any bad token) + delivery.cr (ranges, validators; `safe_disposition`: HTML and SVG are always downloads), `config.storage` (`STORAGE_URL`, `STORAGE_SECRET`; services by name; strict environments refuse a place that was not chosen or does not last); cql.cr + cql/ (`require "azu/storage/cql"`: `Blob` and `Attachment` on the `azu_storage_*` tables, `Storage.bind(schema)`; a file is deleted after the commit, and on a rollback when it is new; `Attachment.change` writes first, or SQLite refuses it; attachments.cr: `include Azu::Storage::Attachments` gives a model `has_one_attached`/`has_many_attached`, `One`/`Many`, `preload_attachments`; serving.cr: `Blob#redirect_path`, `#proxy_path`; direct_upload.cr: `Storage.direct_upload!` for an endpoint the app writes (a built-in route would have to be public, where nobody is signed in), `Blob#signed_id`, `attach(signed_id)` asks the service whether the file came; the disk takes the `PUT` in `UploadServer`; client/azu_storage.js is GENERATED from js/azu-storage.js and served by `Storage.app`: it uploads the files of `data-direct-upload` inputs on submit); joobq.cr (`require "azu/storage/joobq"`): `PurgeJob` (has the key, so a retry works after the row is gone), `MirrorJob`, `AnalyzeJob`, `SweepJob`, `dependent: :purge_later`; docs/how-to/file-handling/storage-jobs.md, docs/reference/api/storage-records.md; spec/azu/storage/database.cr has the migration and runs an example on SQLite and PostgreSQL; spec/azu/storage/mock_store.cr is the S3 server of the specs; docs/reference/api/storage.md; variants.cr (`require "azu/storage/variants"`: `Blob#variant`, made at its signed address, kept as a `VariantRecord` with a blob attached), transformer.cr (`ImageType.of?` by first bytes, `Variation`, `Transformer::Vips`/`ImageMagick`), command.cr (`Storage::Command` runs every external program: no shell, no app environment, timeout, slots), previews.cr (`Previewer::Poppler`/`FFmpeg`: an image of a PDF or a video for `Variant#make`), analysis.cr + analyzer.cr (`Blob#analyze`: size, duration, pages into the metadata), media_type.cr (first bytes; playlists are no known type), ffmpeg.cr (the flags that keep FFmpeg to one file and one demuxer), cql/local_copy.cr
├── mailbox/            # Opt-in inbound mail (`require "azu/mailbox"`, loads azu/mail); `Azu::Mailbox.parse(raw)` -> Mail (mail.cr), parser.cr (parts, bodies, files), header.cr (unfolding, RFC 2047 words, RFC 2231 parameters, address lists), content.cr (base64, quoted-printable, a fixed list of charsets). Malformed mail never raises (`Mail#problems`), only `TooLarge` does; the spec fuzzes it (`AZU_FUZZ_SEED` replays). cql.cr + cql/ (`require "azu/mailbox/cql"`): `InboundEmail.receive!` keeps a mail once (SHA-256 of recipient and raw message, unique index), `Mailbox.bind(schema)`, `config.mailbox.sources` says where raw messages go: `Sources::Table`, or `Sources::Storage` with storage.cr (`require "azu/mailbox/storage"`), and reading looks in both; spec/azu/mailbox/database.cr runs each example on SQLite and PostgreSQL and in both places; cql/{base,router,lifecycle}.cr: `Mailbox.routing`, `Mailbox::Base`, `InboundEmail#route` (claimed with one conditional UPDATE), conductor.cr (what the dashboard's Mailbox tab does by hand, through `Instrumentation.inbound_mail_tools`), joobq.cr (`require "azu/mailbox/joobq"`): RoutingJob, SweepJob, IncinerationJob; ingress.cr + ingress/ (`require "azu/mailbox/ingress"`): `Mailbox.app` to mount, one `Ingress` per sender in `INGRESSES` (relay, postmark, sendgrid, mailgun, ses; each 404 without its `MAILBOX_*` variable), 204 only once kept, replays.cr binds a Mailgun token to one mail, topic.cr checks an SNS message (topic, address of the certificate, signature) for ses.cr, which reads S3 with cloud/amazon.cr (not azu/storage, whose boot check wants `STORAGE_URL`), configuration.cr has the boot check; docs/reference/api/mailbox.md, docs/how-to/mail/receive-mail.md
├── vite/               # Opt-in Vite (`require "azu/vite"`): `vite_tags`/`vite_react_refresh` template functions, Manifest (build manifest → tags), `config.vite` (hot file ignored in strict environments; boot check for declared `entrypoints` only); docs/reference/templates/vite.md
├── inertia/            # Opt-in Inertia (`require "azu/inertia"`): `Inertia::Response(Props)` (page JSON or root template with `data-page`), `Inertia::Handler` (409 on stale version, 302→303), Page (shared props, partial reloads, `errors`), Flash::Cookie (`INERTIA_SECRET`); reopens `Response::ValidationError#to_s(context)` so an Inertia request is redirected back with errors; inertia/testing.cr adds `response.inertia`; docs/reference/api/inertia.md
├── native/             # Opt-in native desktop apps (`require "azu/native"`; nothing changes without `AZU_NATIVE_SOCKET`): boot.cr (standalone like env.cr: data folder, kept secrets, `DATABASE_URL`, before `require "azu"`), native.cr (binds a private Unix socket in place of TCP, stops when the shell closes), bridge.cr (native calls and events, JSON lines; names no toolkit), dialog/menu/window/shortcut/keychain/updater.cr (one wrapper per call of `native/shell/src/features.rs`; `on_ready` runs once the shell is there), pty.cr + terminal.cr + terminal_channel.cr (a program on a pseudo-terminal: fork through Crystal's internal `fork_for_exec`, pinned by terminal_spec.cr: recheck before moving the Crystal floor), testing.cr `Native.fake`; docs/reference/api/native.md
├── features/           # Opt-in feature flags (`require "azu/features"`): `Azu::Features.define/active?/enable/rollout/with`, Registry (`config.features`; order: `FEATURE_<NAME>`, scope switch, global switch, percentage, default), Store::Memory/Redis (cached per ttl), `require_feature` endpoint macro, `feature()` template function; docs/reference/api/features.md
├── joobq/              # Opt-in JoobQ bridge (`require "azu/joobq"`, module `Azu::Jobs`): Traced (request id in the job), Middleware, enqueue_later + Handler, Events; docs/reference/api/joobq-bridge.md
├── cql/                # Opt-in CQL bridge (`require "azu/cql"`), see docs/reference/database-dashboard.md; driver.cr picks CQL's native engine pool (default for postgres://) or crystal-db (`driver: :db`, `AZU_CQL_DRIVER`); middleware.cr answers 404/409/422 for CQL's errors and reads the body before the request's transaction (received_body.cr); models.cr lists the program's models (names, columns, scopes, relations) for the CQL Runner's suggestions
├── http2/              # Opt-in HTTP/2 (`require "azu/http2"`, needs the azutoolkit/http2 shard): ALPN `h2` on the TLS listener, `config.http2` (limits, `cleartext`), connections handed to `HTTP2::Server` with the HTTP/1 request clock released; docs/how-to/deployment/enable-http2.md
├── http3/              # Opt-in, experimental HTTP/3 (`require "azu/http3"`, needs the azutoolkit/http3 shard and OpenSSL >= 3.5): off unless `HTTP3_ENABLED=true`; `App#start` also binds UDP on the TLS port and serves the same handler chain, `Alt-Svc` on HTTP/1.1 and HTTP/2 responses, `config.http3`, BootError without TLS or with an older OpenSSL; docs/how-to/deployment/enable-http3.md
├── sim/                # Opt-in deterministic simulation (`require "azu/sim"`, entry point sim/sim.cr; compiles only with `-Dazu_sim`): World (one seed drives the virtual clock, randomness and which fiber runs next), stdlib_patches.cr (reopens Time, Random::Secure, `Random.thread_default` (rand), sleep, spawn, Fiber, select timeouts: recheck each one before moving the Crystal floor), Faults, Trace, Client (the in-process "network"), Runner + CLI (`Azu::Sim.main`: --seeds, --replay, --faults/--chaos, --json, --trace-json, --replay-bundle), MCPServer (`--mcp`: sim_run, sim_replay, sim_list over stdio); sqlite.cr (a database per universe, statements as scheduling points), postgres.cr (a real server: crystal-db driver, lock waits read from `pg_locks`) and joobq.cr (jobs on virtual time) are required separately. Socket/pipe reads, `Socket#connect`, `Process#wait` and `Fiber.syscall` (DNS lookups) are external windows (`World#external`): no task runs and virtual time stands still until they return; docs/reference/api/sim.md
├── flight_recorder/    # Opt-in Flight Recorder (`require "azu/flight_recorder"`, no flag): Handler keeps the last scrubbed requests in a ring and writes a Replay Bundle (`azu.replay-bundle/1`) when a request raises; joobq.cr adds JobMiddleware; the simulator replays a bundle with `--replay-bundle`; docs/reference/api/flight-recorder.md
├── testing/            # Opt-in test client (`require "azu/testing"`, entry point testing/testing.cr): Client, WebSocket, Sessions, CookieJar
├── dev/                # Opt-in dev tooling (`require "azu/dev"`, entry point dev/dev.cr)
│   ├── configuration.cr        # Configuration#performance_*, #performance_monitor, #development_tools
│   ├── performance_metrics.cr  # Request/cache/component metrics
│   ├── performance_monitor.cr  # Handler::PerformanceMonitor
│   ├── performance_reporter.cr # Log/JSON reporters
│   ├── development_tools.cr    # Profiler, memory leak detector
│   ├── dashboard_snapshot.cr   # Dev::DashboardSnapshot: what the dashboard page shows, collected once per page
│   ├── telemetry.cr            # Dev::Telemetry: 1 Hz JSON snapshots to azu dev's dashboard over AZU_TELEMETRY_SOCKET (`dashboard_export.cr` is its `dashboard` section: mail deliveries from `MailStore` under `mailers`, the flags under `flags`, the handler chain with a note per Azu handler under `pipeline`: `DashboardSnapshot::PIPELINE_NOTES`, which the Routes tab's flowchart draws too: `pipeline_mermaid` is its Mermaid source, drawn by `drawCharts` in dashboard.js with `dev_dashboard/vendor/mermaid.min.js` (MIT, 3.5 MB, served by the handler at `<path>/mermaid.js`; replace the file to update it))
│   ├── dev_dashboard.cr        # Handler::DevDashboard (also /errors/<id>, errors.json)
│   ├── error_store.cr          # ErrorStore: server errors kept for the Errors tab (fed by Instrumentation.on_exception)
│   ├── llm_store.cr            # Dev::LLMStore: recent `Azu::LLM.call` events for the telemetry's `llm` section (counts, tokens paid for, digests only)
│   ├── mail_preview_page.cr    # Dev::MailPreviewPage: one `Mail::Preview` at `<path>/mail/preview?name=`, its HTML in a sandboxed frame
│   ├── trace.cr + traces.cr    # Dev::Trace/TraceStore (one request or job with its spans; newest 200 + newest 50 slow or failed) and Dev::Traces, which fills them: PerformanceMonitor opens and closes a request's, `Instrumentation.on_job` a job's; an operation goes to the trace of its fiber (`Fiber#azu_trace`), else to the request with the id of its `RequestContext`; `HTTP::Client.def_around_exec` times outgoing requests; `config.traces` (payloads off by default, scrubbed by the Flight Recorder). dev_dashboard/traces_section.cr: the list (Requests tab, its rows carry `data-flags` for `Widgets#flag_list`) and the waterfall page `<path>/traces/<id>`, which the drawer (`openTrace` in dashboard.js) shows beside the list (`<path>/traces.json` and `<path>/traces/<id>.json` are what azutoolkit/mcp's `azu_traces_list` and `azu_trace_get` read: add fields, do not rename them); telemetry `traces`: names and times only
│   ├── catalog.cr + catalog_map.cr + seen.cr + erd.cr  # Dev::Catalog (endpoints, channels, tables, `Instrumentation.catalog` sections: what the app declares; `<path>/catalog.json`), Dev::CatalogMap (the architecture map: declared lines solid, seen ones dashed), Dev::ERD (the tables and foreign keys of the Data part's diagram; both are drawn on dev_dashboard/canvas.js: pan, zoom, drag, minimap, stored places and `azdCanvas.layout`, tested by js/test/canvas.test.mjs; erd.js draws the tables' lines, map.js the map's lines and selection, and merges a refresh into the map that is drawn) and Dev::Seen (what each endpoint, job or run was seen using, filled when a trace closes). A module adds a section with `Instrumentation.catalog("jobs") { }` (joobq/catalog.cr, runs.cr, mailer.cr, mcp.cr)
│   ├── box_report.cr           # Dev::BoxReport: all that is known of one box of the map (findings, numbers, what a change reaches, code), read from the stores of the other tabs; nothing is recorded for it. Page: dev_dashboard/box_page.cr at `<path>/catalog/box?name=services/Orders` (`box.json`), which the map's drawer fetches (`showBox` in dashboard.js). source.cr reads the line of each handler at compile time, in a reopening of `Router::Target` that only azu/dev loads. dev_dashboard/document.cr is the frame of such a page (also TracePage)
│   ├── mail_store.cr           # Dev::MailStore: recent azu/mail deliveries for the Mail tab (fed by Instrumentation.on_mail; metadata only). The Features tab reads `Instrumentation.feature_flags`, which azu/features sets
│   ├── mailbox_store.cr        # Dev::MailboxStore: recent azu/mailbox events, and what its tables hold, for the Mailbox tab (asks the database only after an event or a minute; metadata only)
│   ├── storage_store.cr        # Dev::StorageStore: recent azu/storage operations for the Storage tab (Instrumentation.on_storage; no key or file name) and the count of the tables (`Instrumentation.storage_kept`, once a minute, never in the telemetry) and the programs found (`Instrumentation.storage_tools`)
│   ├── inbound_mail_page.cr    # Dev::InboundMailPage: one kept inbound mail at `<path>/mailbox/mail?id=`; strangers wrote it, so its frame loads nothing from elsewhere
│   ├── local_request.cr        # Dev::LocalRequest: who may reach the endpoints that run code (loopback client and Host, same origin, no forwarded client), and `reader_refusal` for the page of an inbound mail
│   ├── panel.cr                # `Azu::Dev.panel("id", "Label") { MyPanel.new }`: a dashboard tab of a library or the app (`Dev::Panel`: `content`, `count`, `perform` for its `action_button`s and `action_field`s, posted to `<path>/panels/run`; `part_tabs`; `workflow`, a vertical stepper: the server writes each step's `data-state`, dev_dashboard/workflow.js takes over only what changed after a refresh so that dashboard.css can animate it, and `FlowStep#running` is what makes the page refresh often)
│   ├── tasks.cr                # The runs of the app's tasks for the Task Runner tab; `Azu::Dev.task` is the older name of the app's `task`
│   ├── settings.cr             # Dev::Settings: the Config tab's settings; writes only git-ignored `.env.local`/`.env` (tempfile + rename, 0600), a secret shown one at a time
│   ├── flags.cr                # Dev::Flags: a new flag, defined at once (`Instrumentation.feature_control`) and in `src/initializers/features.cr`
│   ├── sign_in.cr + example.cr # The REST client: `X-Azu-Sign-In` makes the request's principal (LocalRequest rules; `Azu::Dev.sign_in` for an app's own sessions), `Example` fills a route in from its contract; dev_dashboard/rest.js is the tab (`azdJSON`: colours, mistakes and indentation of JSON without parsing its numbers, tested by js/test/json.test.mjs)
│   ├── cql_runner.cr + cql_runner/program.cr  # The CQL Runner tab: a snippet compiled with `config.cql_runner.requires` in a directory that stays the same (Crystal caches by path) and run as a child process, rolled back unless committed; `Mode` explain and explain_analyze show the plan of each statement it sent and never commit; program.cr is the child's half and is loaded by nothing else; `syntax` asks `crystal tool format` while the snippet is typed (no lock), `check` compiles with `--no-codegen`; dev_dashboard/cql.js colours and suggests (its method lists are checked against CQL by cql_editor_spec.cr). dev_dashboard/editor.js + editor.cr are the editor it shares with the SQL editor: a language gives it `parts`, `candidates`, `insert`, `check`, `run`; problem.cr is an error with its place
│   ├── data_browser.cr + sql_box.cr  # The Database tab's Browse section (dev_dashboard/browse_section.cr, run by dev_dashboard/database.js, a script of its own before dashboard.js): `DataBrowser` reads one page of a declared table (`POST <path>/data`; names checked and quoted, values bound by the column's type, secret columns never read until revealed), `SQLBox` checks a statement with `EXPLAIN` (`validate`) and runs it (`POST <path>/sql`), a problem with its place and the closest name
│   ├── exception_signals.cr    # The exception page's "Performance context" panel
│   ├── observation.cr + remote_view.cr  # Whether the stores are filled outside development (`Dev.observing?`; off unless azu/dev/remote turns it on, and then everything goes through `Azu::Redaction` (src/azu/redaction.cr) before it is stored), and what a page for another machine leaves out: sections ask `remote?`
│   ├── dashboard_pages.cr      # Handler::DashboardPages: the read-only pages `Handler::DevDashboard` and the remote server share
│   ├── remote/                 # Opt-in remote dashboard (`require "azu/dev/remote"`, entry point remote/remote.cr, loaded by dev/remote.cr: Crystal finds `x/x.cr` of a shard for the first level only, so a nested entry point needs a file of its own (`spec/azu/shard_paths_spec.cr`); `REMOTE_DASHBOARD_PEOPLE`, or `REMOTE_DASHBOARD_ENABLED=true`): `App#start` also binds a private listener on a thread of its own; approvals.cr (`Approvals`: who decides), signed_approvals.cr (the default: documents signed with SSH keys of the people listed in the config or in `REMOTE_DASHBOARD_ASKERS`/`_APPROVERS`, no server; `REMOTE_DASHBOARD_PEOPLE` without approvers lets them in on an `Entry` they sign themselves; the CLI writes the same documents, so change both), oauth_approvals.cr (introspection, believed 15 s, fail closed), ssh_signature.cr + ed25519.cr (OpenSSH signatures, hardware keys too; vectors in spec/fixtures/sshsig), dpop_proof.cr (the proof of each request, without authly), sessions.cr (audited start and end, `Observation.watch`), content_policy.cr (the page's scripts by hash: a new `script { raw ... }` goes in its list), server.cr (an allowlist of pages, 404 for the rest), changes.cr + editors.cr (edit mode, `REMOTE_DASHBOARD_EDIT`: one `Editor` per kind turns a question of the page into a `Plan` whose facts hold all the change depends on; the kept document is signed to the letter, recorded, then made once. The CLI reads the document: change both); docs/reference/dev/remote-dashboard.md
│   └── dev_dashboard_component.cr + dev_dashboard/  # The dashboard page and its sections
├── helpers.cr          # Main require & DSL macros of the template helpers
└── helpers/            # Template helpers
    ├── registry.cr     # Thread-safe helper registration
    ├── context.cr      # HTTP context for templates
    ├── i18n.cr         # Internationalization system
    ├── util.cr         # Shared utility functions
    ├── html_truncator.cr  # The scanner behind `Util.truncate_html` (tags kept, open elements closed at the cut)
    └── builtin/        # Built-in helpers
        ├── form_helpers.cr
        ├── asset_helpers.cr
        ├── url_helpers.cr
        ├── component_helpers.cr
        ├── date_helpers.cr
        ├── number_helpers.cr
        └── html_helpers.cr

spec/
├── integration/        # Integration test suites
├── browser/            # Playwright tests, not part of `crystal spec`: `spec/browser/run.sh` (SPARK_BROWSER_REQUIRED=1 fails without a browser). security.cjs drives the playground (CSRF, cross-origin POST, WebSocket origins, TRUSTED_PROXIES), each refusal with a negative control that removes the protection (broken_playground.cr switches one CSRF check off); spark_restart.cjs kills and restarts the server; the other spark_*.cjs test the Spark client; sql_editor.cjs and cql_editor.cjs drive the dashboard's two editors on cql_app.cr; storage_upload.cjs drives azu_storage.js on storage_app.cr. dashboard_tools.cjs drives the REST client, settings, flags, catalog, tasks and a panel's workflow on tools_app.cr. CI: browser.yml, called by crystal.yml for code and Spark changes
├── azu/handler/        # Handler-specific tests
└── azu/dev/            # azu/dev specs (they require "../../../src/azu/dev/dev")

website/                # The marketing site (names no other framework: `check.mjs` fails on one; samples written for it are in src/snippets/site): src/ (pages, partials, snippets, assets), lib/toolkit.mjs (one page per toolkit project: CQL, JoobQ, Authly, Session, CLI, Flint), lib/apps.mjs (the Apps page and one page per application built with the toolkit: Authority, Vintage, Northstar Ledger, JoobQUI; `MOVED`: addresses that forward), build.mjs (no dependencies; charts from benchmark/snapshots, features page from docs/explanation/features.md, version from shard.yml), check.mjs, deploy.sh
website/portal/         # The docs portal (VitePress, dev-only node): one space per toolkit repo and one each for Flint, Authority, Vintage and Northstar Ledger (`branch: "main"`, `api: false` in projects.mjs; `shard` when `shard.yml` is not at the root), built from each repo's docs/ + SUMMARY.md (scripts/sync.mjs, convert.mjs turns the docs' block tags into VitePress); check.mjs, llms.mjs, redirects.mjs (forwards moved pages), lighthouse.mjs, api-docs.sh (crystal docs per release tag)
native/shell/           # The desktop shell of azu/native: a Rust crate on Tauri 2 (`cargo test`, `cargo clippy`, `cargo fmt` there). window.rs answers `app://localhost`, backend.rs forwards to the app (cookies, redirects, Origin), streams.rs carries WebSockets and event streams, process.rs supervises the app, features.rs answers the native calls (dialogs through `rfd` and notifications through `notify-rust`, never Tauri's plugins: those replace the page's `confirm` and `Notification`); page/azu_native.js is GENERATED from js/azu-native.js. CI: native-shell.yml, Linux and macOS
js/                     # Spark client source (azu-spark.js), direct uploads (azu-storage.js), build.mjs, typings, node tests (dev-only node)
playground/             # Example application; agentic_app/ is the expense approvals reference app (MCP tools behind AgentGate, the `expense-approval` run with `Azu::LLM.call`, approval and compensations, a Spark status, sim.cr: the pay-or-withdraw race, `EXPENSES_RACY=1` plants it), driven by spec/playground/agentic_app_spec.cr; docs/tutorials/build-an-agentic-app.md. native_terminal/ is the desktop example (a project of its own with azu by path, made with `azu new --native`: terminals in tabs, a menu per system, an AI key in the keychain; its specs and its pages' build run in CI)
docs/                   # Comprehensive documentation
```

## Core Patterns

### Endpoint Definition

```crystal
struct UserEndpoint
  include Azu::Endpoint(UserRequest, UserResponse)

  post "/users"

  def call : UserResponse
    # request object auto-validated from params
    UserResponse.new(user_request)
  end
end
```

### Request Contract

```crystal
struct UserRequest
  include Azu::Request

  getter name : String
  getter email : String

  validate name, presence: true, size: 2..50
  validate email, presence: true, match: /@/
end
```

### Response Object

```crystal
struct UserResponse
  include Azu::Response

  def initialize(@user : User); end

  def render
    {id: @user.id, name: @user.name}.to_json
  end
end
```

### WebSocket Channel

```crystal
class ChatChannel < Azu::Channel
  # All six callbacks are abstract: implement every one, even if empty
  def on_connect
    subscribe "chat"
  end

  def on_message(message : String)
    broadcast("chat", message)
  end

  def on_binary(binary : Bytes)
  end

  def on_ping(message : String)
  end

  def on_pong(message : String)
  end

  def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
  end
end
```

## Code Style Guidelines

### Naming Conventions

- **Classes/Modules:** PascalCase (`UserEndpoint`, `AuthHandler`)
- **Methods/Variables:** snake_case (`create_user`, `user_id`)
- **Constants:** UPPER_SNAKE_CASE (`MAX_CACHE_SIZE`)
- **Type Parameters:** Single uppercase (`T`, `Request`, `Response`)

### File Organization

- One main type per file
- Nested types in same file if tightly coupled
- Handler classes in `handler/` subdirectory
- Test files mirror source structure in `spec/`

### Type Safety Requirements

- Always specify return types on public methods
- Use generics for type-safe contracts: `Endpoint(RequestType, ResponseType)`
- Prefer `struct` for value objects, `class` for stateful entities
- Use union types sparingly; prefer explicit types

### Error Handling

```crystal
# Custom errors inherit from Response::Error
class CustomError < Azu::Response::Error
  def initialize(message : String, context : Azu::ErrorContext? = nil)
    super(title: "Bad Request", status: HTTP::Status::BAD_REQUEST, context: context, detail: message)
  end
end

# Always include context for debugging
error_context = Azu::ErrorContext.from_http_context(context, request_id)
raise CustomError.new("Invalid input", error_context)
```

### Thread Safety

- Use `Mutex.synchronize` for shared state
- Component registry uses thread-safe patterns
- Cache stores are mutex-protected
- Avoid global mutable state

## Testing Patterns

### Unit Test Structure

```crystal
describe MyHandler do
  it "handles valid request" do
    context = create_context(method: "GET", path: "/test")
    handler.call(context)
    context.response.status_code.should eq 200
  end
end
```

### Integration Tests

- `spec/integration/` calls handler chains with a hand-built context (`IntegrationHelpers`)
- For real requests bind an `HTTP::Server` on a free port (`bind_unused_port`) and use an HTTP client (`wire_spec.cr`)

### Test Helpers

```crystal
include IntegrationHelpers  # Context creation utilities

context, io = create_context("POST", "/users", headers, body) # io receives the response
```

## Performance Considerations

### Optional Subsystems

The dev dashboard, performance monitor, profiler and reporter live in `src/azu/dev/` and load with
`require "azu/dev"`. Core only calls `Azu::Instrumentation` (a nil check without subscribers), so
`require "azu"` alone pays nothing. Building with `PERFORMANCE_MONITORING=true` makes `require "azu"` load
`azu/dev` too.

### Caching Strategy

- Router: no path cache. A static route is found without allocating; a route with parameters allocates only their
  values and the params hash (`clear_path_cache` is kept and does nothing)
- No component pooling: components are plain objects created where they are rendered
- Templates: with `template_hot_reload` off (default outside development/test/pipeline) they are preloaded:
  `Azu.prepare` reads and parses every template file once into an immutable name => template map (the Crinja
  environment's loader, so includes/extends use it too) and `Templates#load` is a hash lookup; a syntax error
  fails the boot (`template_preload_ignore` globs opt files out). With it on (development) `Templates#load` checks mtimes and Crinja re-reads the file
- Rendering: `src/azu/templates/crinja_patches.cr` reopens Crinja 0.9.0 to cut what it allocates per `{{ }}` and per
  loop iteration (a loop body of plain tags shares one context); `spec/azu/templates_crinja_patches_spec.cr` pins the
  output, `spec/azu/allocation_budget_spec.cr` the bytes. Check every reopening before moving the Crinja pin
- Multi-store cache: Memory (default), Redis (production)

### Optimization Checklist

- [ ] Use struct for value objects (stack allocation)
- [ ] Use compile-time conditionals for optional features

## Dependencies

| Shard          | Purpose                  |
| -------------- | ------------------------ |
| schema         | Type-safe validation     |
| crinja         | Jinja2 template engine   |
| redis ~> 2.9.0 | Cache, pub/sub, presence, throttle |

## CI/CD Notes

- **Triggers:** pushes to master and to `vintage/landing/**` (the commit Vintage would land; it waits for the `ci-passed` job, which needs every other job but `release`: add a new job to its `needs`), `workflow_dispatch` and a nightly run (the `latest` Crystal leg floats); no `pull_request`.
  A `changes` job in `crystal.yml` classifies the push by its git diff (a path is code unless known to be docs, so a new
  path runs the tests): docs-only pushes run only the docs jobs, `js/**` only the Spark client job, and the release needs
  a push that changed code. A push to master also counts as code while code merged since the latest release is
  unreleased (a release that found master moved is left to the next push, which may be docs- or website-only). A new job that must run for some paths goes into that classifier's `case`, not into a path filter
- **Website:** documentation links on the site go to the docs portal at `/docs/` (`{{doc docs/<file>.md}}`, addresses derived from `docs/SUMMARY.md` by `website/lib/docs.mjs`). `website.yml` also builds `website/portal` from all eleven repos (the six toolkit ones, `flint`, `joobqui`, `authority`, `vintage` and `northstar-ledger`, cloned anonymously at the branch `projects.mjs` names, the default branch otherwise (`scripts/sources.mjs` lists them for the workflow): each must be public with `docs/SUMMARY.md` there; nightly too, since the others cannot trigger it), gates Lighthouse accessibility/SEO at 95, and `deploy.sh` puts it in `docs/`. `scripts/check_versions.cr` (docs job) fails when README or docs pin another azu version than `shard.yml`, or claim another Crystal floor. `website.yml` builds `website/` and pushes it to the `gh-pages` branch (GitHub Pages at the custom domain https://azutoolkit.org/; `website/lib/site.mjs` is the one place that names the address, for the site, the portal and its scripts, and the build writes the branch's `CNAME` from it;
  each deploy replaces the whole branch), on a push that changes `website/**` and after each Crystal CI run on master.
  The classifier ignores `website/*`: a site-only push tests and releases nothing. `website/check.mjs` fails when a snippet
  in `website/src/snippets/` is no longer README code, so change both together
- **Linter:** Ameba (`ameba ~> 1.7.0`, a development dependency) on `src/` in the `test` job, max cyclomatic complexity
  10; `.ameba.yml` excludes, per rule, the files that broke it when the step was added (a baseline to shrink)
- **Container:** crystallang/crystal:1.22.1. The test jobs install `lld` and set `CC: cc -fuse-ld=lld`: the image's
  binutils 2.46 `ld` reads the `@` in Crystal's symbol names as symbol versions, and a binary exporting more than
  32767 of them dies at start (`undefined symbol: environ`); `-Wl,--no-export-dynamic` does not help. Locally in that
  image: `apt-get install lld` and `export CC="cc -fuse-ld=lld"`
- **Simulation:** both test jobs run `crystal spec -Dazu_sim spec/azu/sim` and `playground/sim/ledger_sim.cr` (the planted race must be found, the fixed ledger must be green)
- **Services:** Redis 7 (cache, pub/sub, presence, throttle specs) and PostgreSQL 16 (`AZU_TEST_PG_URL`, the CQL bridge specs; they are skipped without it)
- **Excluded from complexity:** dev/ (dev_dashboard, performance_monitor, performance_reporter) and helpers/ (asset, date and form helpers, i18n, util): the list in `.ameba.yml`
- **Releases:** every green push to master that changed code is a release: the `release` job commits the `shard.yml` version
  straight to master and tags that commit (no bump PR; it pushes with the `RELEASE_TOKEN` secret, as master is
  protected). Do not bump `shard.yml` by hand; put `(MINOR)` or `(MAJOR)` in a commit message to pick the bump

## Common Tasks

### Adding a New Endpoint

1. Create request struct with validations
2. Create response struct with render method
3. Create endpoint with HTTP method macro
4. Add tests in spec/integration/

### Adding Middleware

1. Create handler in `src/azu/handler/`
2. Implement `call(context)` method
3. Chain with `call_next(context)`
4. Add it to the array given to `start` (`defaults: true` puts it inside the default stack)

### Adding a Component

1. Static markup: create a class including `Azu::Component` and implement `content`
2. Live views: inherit `Azu::Spark::Component`, declare `prop`/`state`, implement `render`
3. Expose client events with `event def` and bind them with `spark_click` etc.
4. Render with `Azu::Spark.render` (see `docs/explanation/spark-live-views.md`)

## Template Helpers

Azu provides built-in template helpers for common web development tasks.

### Quick Reference

```jinja
{# Forms #}
{{ form_tag("/users", method="post") }}
  {{ csrf_field() }}
  {{ text_field("user", "name", required=true) }}
  {{ submit_button("Create") }}
{{ end_form() }}

{# Links #}
{{ link_to("Home", "/", class="nav-link") }}
{{ button_to("Delete", "/posts/1", method="delete") }}

{# Assets #}
{{ stylesheet_tag("app.css") }}
{{ javascript_tag("app.js") }}
{{ image_tag("logo.png", alt="Logo") }}

{# i18n #}
{{ t("welcome.title") }}
{{ t("greeting", name=user.name) }}
{{ date | l("date.short") }}

{# Numbers #}
{{ price | currency("$") }}
{{ count | number_with_delimiter }}

{# Dates #}
{{ created_at | time_ago }}
{{ date | date_format("%Y-%m-%d") }}

{# HTML #}
{{ content | safe_html }}
{{ text | highlight("search") }}
```

### Custom Helpers

```crystal
# Register a custom filter
Azu::Helpers.filter :shout do
  target.to_s.upcase + "!"
end

# Register a custom function
Azu::Helpers.function :greet do
  "Hello, #{arguments["name"]}!"
end
```

See `docs/reference/templates/helpers.md` for full documentation.

## Troubleshooting

### Common Issues

- **Route not found:** Check macro registration with `get`, `post`, etc.
- **Validation errors:** Ensure request includes `Azu::Request` module
- **WebSocket issues:** Verify channel inherits from `Azu::Channel`
- **Cache misses:** Check TTL settings and store configuration

### Debug Mode

```crystal
Azu.configure do |config|
  config.env = Azu::Environment::Development
  config.template_hot_reload = true
end
```

## Reviews go through Vintage

Changes to this repository are reviewed and landed in Vintage (https://vintage-90pk.onrender.com/azutoolkit).

- Push the branch, then open the review with the Vintage MCP tool `vintage_submit_changeset` (repository, head,
  title, intent, why, claims). For a new commit on an open review, push and call it again with `review`.
- Do not open a pull request with `gh` or the GitHub API unless the user asks for one. Vintage adopts a
  hand-opened pull request with the owner of the GitHub account as the review's author, and the author of a review
  cannot approve it: with one maintainer, nobody can. A review opened by the agent is approved by its supervisor.
- Follow the review with `vintage_wait_for_work`, and ask to land with `vintage_request_land` once its policy is met.
- A session without the Vintage tools pushes the branch and says so.
