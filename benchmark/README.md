# Framework benchmarks

A reproducible suite that measures Azu next to other Crystal web frameworks on the same machine, with the
same responses, the same compiler and the same load. It exists so that any statement about Azu's speed has a
source: a command, a result file and a stated machine. **This page contains no numbers on purpose.** (Two runs are committed as snapshots under `benchmark/snapshots/`, and the repository README quotes them: one of the database scenarios on PostgreSQL (see [PostgreSQL](#postgresql)), and the main one: Azu 1.5.3 with CQL 1.1.2 on Crystal 1.22.1, from a clean tree at the commit the snapshot names, so `scripts/bench.sh` at that commit builds the same apps. The older snapshot beside it, Azu 0.5.123, is kept for the record and is not reproducible from a commit.) Numbers
belong to a result file (`benchmark/results/`, git-ignored) and to the machine that produced it. The suite
does not declare winners: it reports medians with their spread, and says when a run was too noisy to quote.

```sh
scripts/bench.sh                     # seed the database, build every app, check conformance, measure, write results
scripts/bench.sh env                 # print the environment only
scripts/bench.sh build               # build only
scripts/bench.sh conformance         # start every app and diff its answers against the contract
scripts/bench.sh run --apps azu,kemal --scenarios plaintext,json --runs 7 --duration 15
node --test "benchmark/driver/test/*.test.mjs"   # tests of the statistics, the wrk parser and the contract
```

## What is measured

Every app serves the same routes and answers with byte-identical bodies and the same media types. The
expected answers are written down in `benchmark/driver/contract.mjs`, independently of the Crystal fixtures in
`benchmark/apps/common/bench.cr`. `scripts/bench.sh conformance` (also run before every measurement; it also sends two requests on one keep-alive socket) requests
every route over a raw socket with exactly the bytes `wrk` sends (request line and `Host`, nothing else: no
`Accept`, `Accept-Encoding` or `User-Agent`) and diffs status, media type and body. It also asserts the framing
(a `Content-Length`, not chunked; no `Content-Encoding`; no `Connection: close`), and that the app wrote
nothing to stdout or stderr while serving the measured routes (the 200 requests, the keep-alive pair and the WebSocket handshake), because logging would be part of the cost. Logging on a 404 is allowed, because 404s are not measured and several frameworks log a missing route at ERROR by design; it is reported ("logs on 404" in the Apps table). An app that is not built, does not start or is not conformant makes the run fail and names it, unless `--allow-skip` is given: a requested app never drops out of a result silently. An app that deviates is
excluded from the run, not measured.

| Scenario | Request | What it exercises |
|---|---|---|
| `plaintext` | `GET /plaintext` -> `Hello, World!` (`text/plain`) | the floor: accept, parse, route, write |
| `json` | `GET /json` -> `{"message":"Hello, World!"}` | JSON serialization of a small value |
| `routing` | `GET /api/v1/resource<N>/<id>`, N cycling over 100 routes, ids over 997 values | a router with 100 parameterised routes, parameter extraction |
| `template` | `GET /template` -> an HTML page with a 20 item list, names HTML-escaped | the framework's template engine, escaping |
| `db_single` | `GET /db/item/<1..1000>` -> one row as JSON | one SQLite query per request through the framework's data access |
| `db_multi` | `GET /db/items` -> the first 20 rows as a JSON array | a 20 row query and array serialization |
| `websocket` | 50 clients on `/ws`; each message sent is broadcast to every client, the sender included | WebSocket fan-out (deliveries per second, latency send to receive) |

Unknown paths answer 404 (only the status is compared). The SQLite file is created by `benchmark/db/seed.sh`
(1000 rows) and opened by every app with the same pool size.

Per app the suite also records the startup time (process spawn until the first `200` on `/plaintext`), the
resident set size right after startup, and the RSS (`VmRSS`) and peak RSS (`VmHWM`) after each scenario. The
RSS columns are cumulative over the scenarios that ran before, because one process serves all of them.

## The apps

One program per framework in `benchmark/apps/<name>/src/app.cr`, built with `crystal build --release
--no-debug`, with versions pinned in `shard.yml` and `shard.lock` (the lock files are committed).

| App | Stack | Notes |
|---|---|---|
| `baseline` | `HTTP::Server`, a hand-written `case` on the path, ECR, crystal-sqlite3, `HTTP::WebSocketHandler` | the ceiling for this stack with no framework; its "router" is not a router |
| `azu` | `Azu::App`, default handler stack minus the request logger (`RequestId`, `Rescuer`, `SecurityHeaders`, `Static`), Crinja, CQL on SQLite, `Azu::Channel` | the only app whose DB scenarios go through an ORM; see "How to read the Azu rows" |
| `kemal` 1.15.0 | default handlers, logging off, ECR, crystal-sqlite3, `ws` | allows any WebSocket origin: the load generator sends none, and Kemal 1.15 refuses that by default |
| `athena` 0.23.0 | default listeners, annotation routing, ECR, crystal-sqlite3 | has no WebSocket support, so `websocket` is skipped |
| `lucky` 1.5.0 | `ErrorHandler`, `RouteHandler`, `RouteNotFoundHandler`, `HTMLPage`, crystal-sqlite3 | Avram is PostgreSQL-only, so raw SQLite; no WebSocket support |
| `azu-min` (opt-in) | `azu` with `Handler::Rescuer` only, plus the `App::Scope` wrapper that every `Azu::App` puts in front of the chain (in-flight counter under a mutex, current app and config) | router + endpoint + Scope + Rescuer: separates the default middleware from the rest. It is not "nothing" |
| `azu-ecr` (opt-in) | `azu` with the shared compiled ECR template instead of Crinja | same endpoint/response path and default middleware; isolates the template engine |
| `azu-min-ecr` (opt-in) | `azu-min` with the shared compiled ECR template | separates middleware overhead while using the same template as baseline, Kemal and Athena |
| `azu-rawdb` (opt-in) | `azu` with crystal-sqlite3 instead of CQL | separates the ORM cost in the DB scenarios |
| `azu-min-rawdb` (opt-in) | both of the above | the closest Azu gets to the baseline in the DB scenarios |

### How to read the Azu rows

- The default `azu` stack runs `RequestId`, `SecurityHeaders` and `Static` on every request. The other
  frameworks' default stacks do not do that work, so a headline comparison should show `azu` next to `azu-min`
  (and, for the DB scenarios, `azu-rawdb` and `azu-min-rawdb`), not `azu` alone.
- The app is written against the `Azu::App` API (routes declared with `app.routes`, the server built with
  `app.server(handlers)`), as at the commit in the result's `git` field. Results from another commit are not
  comparable.
- **The default `azu` template scenario is Crinja against compiled ECR.** Azu renders a Jinja template through the Crinja
  interpreter on each request (parsed once at boot in production, and a `Crinja::Value` hash built per call); the baseline, Kemal and Athena run ECR that the compiler
  turned into straight code. The scenario measures the template systems, not the routers. Select `azu-ecr`
  and `azu-min-ecr` to compile the exact shared `apps/common/template.ecr` used by the other ECR fixtures.
  They render it on every request through the existing Azu endpoint/response path; they do not cache the rendered HTML.
  A compile-time Azu component (`Azu::Component`) variant is not included yet.

  ```sh
  scripts/bench.sh run --apps baseline,azu,azu-ecr,azu-min-ecr,kemal,athena,lucky --scenarios template --runs 5 --duration 10
  ```
- The `routing` scenario requests 99,700 distinct paths (100 routes x 997 ids). Azu has no path cache since its
  segment tree replaced radix, so every request is a lookup either way.

Add `--apps` to choose; the manifest is `benchmark/apps/manifest.json`. An app that cannot be built here is
skipped and said so in the result (`--require-all` turns that into a failure).

## Other languages

`scripts/bench.sh --languages` measures `baseline`, `azu` and `azu-min` next to one framework app per other
language. They serve the same six HTTP scenarios with byte-identical bodies and pass the same conformance check.

| App | Stack | Data layer |
|---|---|---|
| `axum` | Axum 0.8 on Tokio, no middleware (Axum has none by default), minijinja | sqlx, raw SQL |
| `gin` | Gin 1.11 in release mode, `gin.Default()` without its request logger, `html/template` | `database/sql` + go-sqlite3, raw SQL |
| `spring` | Spring Boot 4.2 (Spring MVC on Tomcat, 200 threads), Thymeleaf, default JVM flags | Spring Data JPA (Hibernate) |
| `fastapi` | FastAPI on Uvicorn (uvloop, httptools), one worker, Jinja2 | SQLAlchemy ORM, sync |
| `django` | Django 6.1, the `startproject` middleware, Gunicorn `gthread` (one process, one thread), Django templates | Django ORM |
| `rails` | Rails 8.1 full stack, the production middleware of `rails new`, Puma (one process, 3 threads), ERB | Active Record |
| `laravel` | Laravel 13, the default global and `web` middleware, Octane on FrankenPHP (one worker), Blade | Eloquent |

Each app's directory has a README with its exact versions, every departure from the framework's defaults and
why. Versions are pinned by a committed lock file; the manifest's `stack` field goes into the result.

How these apps plug in: the manifest entry has a `build` command (`./build.sh`), run in the app's directory by
`scripts/bench.sh build`. It installs the pinned dependencies inside that directory and writes the launcher
`bin/<name>`, which the driver starts exactly like a Crystal binary (`PORT`, `HOST`, `BENCH_DB`). They need
Ruby 3.3 with Bundler, PHP 8.3 with Composer, Python 3.13, JDK 21 with Maven, Go 1.24, Rust 1.94 or newer and a
C compiler.

Rules of this comparison, on top of the fairness rules below:

- **One core per server.** `--languages` pins every server to CPU 0 and the load generator to the others. Crystal
  1.22 runs one scheduler thread, so a Crystal app uses one core whatever the machine has; Go, the JVM and Tokio
  would use more. On one core each runtime sees a one-CPU machine and sizes itself (one Tokio worker, `GOMAXPROCS`
  1, the JVM's serial collector), and the process-based servers run one worker (`BENCH_WORKERS`). The numbers are
  requests per second per core. They say nothing about how each stack scales across cores.
- **Default stack, production mode, request logging off**, as for the Crystal apps. What a default stack does per
  request differs a lot: Rails runs 21 middleware and computes an ETag, Laravel encrypts three cookies into every
  response, Django runs its seven middleware, Axum runs none.
- **The framework's own data layer.** Rails, Laravel, Django, Spring and FastAPI (SQLAlchemy) go through an ORM, as
  Azu does with CQL. Gin and Axum have no data layer and send raw SQL, like the baseline.
- **The framework's own template engine.** Only the baseline renders a compiled template; the others interpret
  one that was parsed once.

Known confounds, beyond those listed under "Known confounds":

- **Not the configuration people deploy.** Nobody runs Spring Boot, Gin or Axum on one core, or Rails, Django and
  Laravel with one worker. A deployment sized to the machine gives other absolute numbers.
- **Server choices.** Laravel runs on Octane, its application server, not PHP-FPM, and Octane restarts its worker
  every 500 requests by default. Django's Gunicorn uses the `gthread` worker because the default `sync` worker
  closes every connection. FastAPI's database endpoints are synchronous and run in a thread pool, as its
  tutorial writes them.
- **Runtimes.** The JVM gets a 3 second warm-up per scenario, which may not reach its steady state on one core.
  Ruby runs without YJIT (Rails turns it on from Ruby 3.4). The FrankenPHP binary carries its own PHP 8.6.
- **Not tuned.** Rust is built with Cargo's default release profile, the JVM with default flags, Python on the
  standard GIL build. Tuning any of them moves its numbers.
- **Memory and startup columns** of the report describe the process the driver started. For a server with worker
  processes that is the master, so those columns are not comparable for these apps.

## Fairness rules

1. **Same compiler, same flags.** One Crystal version for every app, `--release --no-debug`, no
   `-Dpreview_mt`: every app runs the single threaded scheduler (the garbage collector may use its own
   threads). Multi-threaded runs are a different experiment and are not covered yet.
2. **Same bytes.** Bodies, status and media type are checked by the conformance script. Headers other than
   `Content-Type` are not compared (each framework adds its own: `Date`, `Content-Length`, `Referrer-Policy`,
   `X-Request-Id`, ...); the extra header names each app sends are printed by `conformance` so the
   differences are visible, not hidden.
3. **Each framework's default stack, request logging off.** No app adds middleware of its own, and none logs
   requests. Lucky logs every pipe at INFO even without its `LogHandler`; its log level is raised to `warn`.
   Whatever else the default stack does (Azu's security headers, Athena's listeners) is part of what a user
   of that framework pays and stays on. `azu-min` exists to show that cost.
4. **Idiomatic, not hand-tuned.** Each scenario is written the way that framework's documentation
   writes it. Where frameworks differ in ways that change the work done, that is a confound and is listed
   below instead of being engineered away.
5. **Same database access budget.** One SQLite file, pool of 4 connections (`BENCH_DB_POOL`) opened at boot for
   every app. With SQLite on a single-threaded runtime the pool size changes little: queries do not overlap.
   WAL mode is persistent in the file (`seed.sh`). The apps pass the same URI options and issue no pragma of their
   own; a search of the CQL sources finds `PRAGMA` only in its schema dump, but what CQL 1.1.2 sends at runtime
   was not traced.
6. **Same sockets.** Plain HTTP connections keep the socket defaults in every app. `TCP_NODELAY` is set on
   upgraded (WebSocket) sockets only, because without it a small frame waits about 40 ms for a delayed ACK. Azu does
   that itself (`app.config.websocket.tcp_nodelay`, assigned directly in the app); the baseline and Kemal get the same
   from a wrapper around `HTTP::Server::Response#upgrade` in `apps/common/ws_nodelay.cr` (the Azu app does not load it: its own setting is what is measured). `BENCH_WS_NODELAY=0` turns it off
   for all apps to measure the socket defaults.
7. **One process per app, same machine, same session, interleaved.** The apps run side by side (idle ones
   cost nothing), and within every repetition each app is measured once, the order rotating, so slow drift of
   the machine hits every app alike.

### Known confounds (read before comparing)

- **Templates**: default Azu renders a Crinja (Jinja) template looked up at request time; the baseline, Kemal,
  Athena, `azu-ecr` and `azu-min-ecr` render ECR, which the compiler turns into straight code; Lucky builds the page with its HTML DSL.
  The `template` scenario compares template *systems*, not routers.
- **Database**: Azu goes through CQL (query builder, model instances); the others call crystal-sqlite3
  directly. `azu-rawdb` removes the ORM from the picture.
- **JSON**: Azu, Kemal and the baseline call `to_json` and write the string; Athena and Lucky hand a value to
  their serializer. Bodies are identical, the work around them is not.
- **Routing**: the baseline dispatches by hand. Azu's segment tree, Kemal's radix tree and Lucky's router are
  compared in the `routing` scenario with 100 routes, which is a small table; deep trees and wildcards are not
  covered.
- **WebSocket**: Azu broadcasts through its `PubSub`; the baseline and Kemal loop over their socket list.
  Athena and Lucky are skipped.
- **Middleware that is not request logging**: see rule 3.

## How a run works

`scripts/bench.sh` (-> `benchmark/driver/run.mjs`):

1. Prints the environment (kernel, CPU, core count, memory, hypervisor flag, governor if exposed, load average,
   Crystal, wrk and node versions, git sha, the pinned shard versions of every app) and stores it in the result.
2. **Refuses to run when the machine is not quiet**: 1-minute load average above `--max-load` (0.5), CPU busier
   than `--max-busy` (10 %) over a 2 second sample, or another `crystal`, `shards`, `ameba`, compiler, linker,
   `wrk`-like process running. The load average lags for minutes after a build, so the runner waits up to
   `--wait-quiet` seconds (default 300) for the machine to settle before it refuses, and checks again at the end:
   the end-of-run check does not use the load average (the run raised it itself): it looks at CPU used by processes that
   are not ours during the run, CPU busy for 2 s after the servers stopped, and foreign compiler/load processes. A
   run that was not quiet is marked noisy; the wait is recorded as `quiet_wait_s`. `--force` runs anyway and records the reasons in the result.
3. Starts every app (pinned, see below), measures its startup time (a single sample), runs the conformance
   check and drops an app that fails it. The idle RSS is sampled after the conformance requests.
4. Per scenario: one unrecorded **warmup** run per app (default 3 s), then `--runs` (default 5) measured runs per
   app of `--duration` seconds (default 10), interleaved. HTTP scenarios use `wrk` (`-t2 -c64 --latency`,
   scenario scripts in `benchmark/driver/*.lua` cycle through routes and ids). The WebSocket scenario uses
   `benchmark/driver/ws_fanout.mjs`: N clients, S senders; a sender sends one message, waits until all N clients
   got it, then sends the next.
5. Writes `benchmark/results/bench-<UTC stamp>.json` and `.md` (git-ignored).

**CPU pinning.** With 4 or more allowed CPUs (read from the process's own affinity, not from the machine) and
`taskset`, the apps run on the first half of them and the load generators on the second half; children inherit the
mask, so every thread is pinned. Crystal runs a single scheduler thread, so each app uses one CPU of its half. The
split assumes neighbouring CPU numbers are not SMT siblings across the cut: where they are, pass the lists yourself (`--server-cpus`, `--load-cpus`, or `BENCH_SERVER_CPUS` / `BENCH_LOAD_CPUS`). The
runner itself (which hosts the Node WebSocket driver) is pinned to the load generator CPUs too. On smaller machines nothing is pinned, and the result says so. On a laptop also fix the CPU governor and
disable turbo, or the first and the last run differ.

## Reproducing

Requirements: Crystal 1.22.1 (`BENCH_CRYSTAL` / `BENCH_SHARDS` name other commands), `wrk` (`apt install wrk`),
node 22 or newer, the `sqlite3` CLI and library, `libmagic-dev` (Athena's mime component), `libevent`, `openssl`,
`libyaml`, `gmp`, and network access to GitHub for `shards install`. Then:

```sh
scripts/bench.sh                # a full run takes about (apps x scenarios x (runs x duration + warmup)) seconds
scripts/bench.sh --apps azu,azu-min,azu-rawdb,baseline --scenarios plaintext,db_single --label azu-breakdown
```

`.github/workflows/bench.yml` runs the same thing on demand (`workflow_dispatch`) and uploads the result files.

### PostgreSQL

`scripts/bench.sh --postgres` measures `db_single` and `db_multi` against PostgreSQL. It seeds the same 1000 rows
(`benchmark/db/seed_pg.sh`) into the database at `BENCH_PG_URL` (default
`postgres://bench:bench@127.0.0.1:5432/bench`) and uses the `-pg` apps of the manifest: each app built with
`-Dbench_pg`, which changes the driver and the placeholders (`?` to `$1`) and nothing else. It needs a
running PostgreSQL server, the `bench` role and database, and `psql`.

- `baseline-pg`, `kemal-pg`, `lucky-pg`, `athena-pg`, `azu-rawdb-pg`, `azu-min-rawdb-pg`: crystal-pg through
  crystal-db's pool.
- `azu-pg`, `azu-min-pg`: CQL with no driver shard loaded, so CQL's own PostgreSQL driver, through crystal-db's
  pool. This is what `CQL::Schema.define` gives an app that does not require `pg`.
- `azu-crystalpg-pg`: CQL on crystal-pg, to tell the ORM's cost from its driver's.

The pool is the same four connections for every app, and each driver handles statements as it does by default,
which is not the same thing: crystal-pg sends a statement to be parsed on every execution, CQL's driver prepares
it once per connection and reuses it. That difference is part of what the `azu-pg` rows measure. Lucky's app
does not use Avram here either: every app but the CQL ones runs the same two raw queries.

An `items` table that is already seeded is kept (`--reseed` recreates it), and one that is not the benchmark's
is refused. PostgreSQL apps and SQLite apps cannot share a run. The CI workflow (`bench.yml`) has no PostgreSQL
service and does not run this mode. The server is not started or pinned by the script: where it runs decides the result. For the committed
snapshot it ran on the apps' two CPUs (`taskset -c 0,1 pg_ctlcluster 16 main start`) with default settings and
`ssl = off`, so that no driver paid for TLS; the result records the server version, `shared_buffers`,
`max_connections` and `ssl`. A database on the same CPUs takes most of them, so this run says less about the
frameworks than the SQLite one does.

## Reading results

- **Use the median** and look at **min and max** and the **rsd** (relative standard deviation, percent) next to
  it. If the rsd of a row is above 5 %, the repetitions disagree and that row is not a number to quote.
- **Relative columns** ("% of baseline") compare medians of the same session. Two apps within the combined
  spread of their runs are not different.
- **Latency is closed loop.** `wrk` keeps 64 connections busy, so the percentiles describe a saturated server
  with a standing queue, not the latency a user sees at a given request rate, and they under-report the tail
  (coordinated omission). `wrk` (as opposed to `wrk2`) also fills in synthetic samples to correct for stalls, so its
  percentiles are partly synthetic. Use them to compare apps with each other under identical pressure, not as service
  times. p99 is shown as the median over the runs and the worst run.
- **WebSocket**: `deliveries/s` is messages received by clients per second (rounds x clients). The Node driver
  is one thread: the report shows its CPU use and flags DRIVER-BOUND above 90 %, where the driver, not the server, was
  the limit.
- **Response size**: the Apps table lists the response bytes per scenario and each app's extra header names; apps that
  send more headers send more bytes, which `wrk` counts in its transfer rate but not in requests per second.
- **Exit status** of `scripts/bench.sh`: 0 success; 1 build/app failure under `--require-all` or `BENCH_REQUIRED`;
  2 invalid usage; 3 refused, the machine is not quiet; 4 finished with INVALID rows.
- **Errors**: non-2xx responses and socket errors are counted per row. Any error in a measured run (or a failed
  run) marks the row INVALID, drops it from the "% of baseline" column and makes the run exit with status 4 unless
  `--allow-errors` is given. Rows with an rsd above 5 % are flagged NOISY, rows with fewer than 5 runs FEW RUNS (the rsd is not shown below 3). Errors in the warmup are recorded.
- **Memory** is RSS of the single process, cumulative across the scenarios before it, and includes the garbage
  collector's retained heap: it says how much the process holds, not how much a request needs.

### Noise

Shared cloud containers and CI runners are noisy: neighbours, CPU steal, frequency changes and a
virtualised clock all move results by more than the differences between frameworks. Therefore:

- numbers from a laptop or a shared container are good for **same-session before/after comparisons only**, for
  example to see whether a change to Azu's router moved `routing` between two commits measured back to back;
- **headline numbers (anything quoted outside a pull request) come only from a pinned, dedicated runner** with
  a recorded environment, at least 5 runs, rsd below 5 % and no `--force`;
- never mix results from different machines or different days in one table;
- a result file records `noisy` reasons and whether `--force` was used, and the Markdown starts with a NOISY banner.
- `shards install --frozen` keeps the pins (under CI or `BENCH_REQUIRED` it is an error when they cannot be kept);
  the result records a hash of every `shard.lock` and whether any was modified.

## Adding an app or a scenario

An app is a directory under `benchmark/apps/` with `shard.yml`, a committed `shard.lock` and `src/app.cr` that
requires `../../common/bench` and serves the routes of the contract on `HOST` and `PORT` (environment), using
`BENCH_DB` for the database. Add it to `manifest.json`. A scenario needs a contract entry in
`benchmark/driver/contract.mjs`, an entry in `manifest.json` (and a wrk Lua script if it must vary the request), and the
route in every app; `scripts/bench.sh conformance` tells you which app is missing it.

## In-process hot path (no network)

```sh
mkdir -p bin && crystal build --release --no-debug benchmark/micro/hot_path.cr -o bin/hot_path && bin/hot_path
```

prints one row per stack and scenario (`/plaintext`, one parameterised URL, `/template`, the bench template rendered
with `view` and parsed-once Crinja on the Azu stacks and with ECR on `baseline`, `/template/request`, the same page
rendered with its request on the Azu stacks (it reads one request variable and sets the CSRF cookie), and
`routing (cycling)`, the URLs of `routing.lua`, warmed with 1200 of them so that every measured path is new to the
router): bytes and nanoseconds
per request through the same `HTTP::Server::RequestProcessor` that serves a connection, without a socket or `wrk`.
`baseline` is a hand-written handler, `azu-min` the router, endpoint and Rescuer, and `azu` the default stack without
the Logger handler, with Static pointed at a fixed non-existent directory; what they add over `baseline` is the
framework's cost per request. **Bytes/request is repeatable to about 0.3%** (GC byte counting granularity), and
`spec/azu/allocation_budget_spec.cr` guards the `/plaintext` and parameterised rows, the `azu` `/template` row and what
`/template/request` adds to it in CI (budgets calibrated on the whole-suite build, which measures a little more than a single-file one); the routing row
has no CI budget.
**ns/request** is the fastest measured window, timed around request processing only, and moves with the machine:
a ns difference under about 15% in a single run is noise, so repeat the run and compare the per-row minimums.
Inputs differ by scenario, so rows of different scenarios are not comparable in ns: compare a row with the same row of
another commit, or with the baseline row.
