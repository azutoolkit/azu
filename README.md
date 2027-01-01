<div align="center"><img width="2560" height="1040" alt="azu-readme-cover" src="https://github.com/user-attachments/assets/68494bb9-c90f-4afb-83bd-6f3a3c872e5c" /></div>

# Azu

[![Crystal CI](https://github.com/azutoolkit/azu/actions/workflows/crystal.yml/badge.svg)](https://github.com/azutoolkit/azu/actions/workflows/crystal.yml) [![CodeQL](https://github.com/azutoolkit/azu/actions/workflows/github-code-scanning/codeql/badge.svg)](https://github.com/azutoolkit/azu/actions/workflows/github-code-scanning/codeql) [![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE) [![Discord](https://img.shields.io/discord/1583870635904606362?label=discord&logo=discord)](https://discord.gg/Br2GMGpnbH)

**Azu is a web framework for Crystal built on typed contracts and real-time.** Every endpoint declares the request it accepts and the response it returns, Azu validates the request before your code runs, and the same contracts give you links, an OpenAPI document and tests. Live components, WebSockets, pub/sub and presence are in the box.

**Website:** <https://azutoolkit.org/> · **Docs:** <https://azutoolkit.org/docs/>

If Azu looks useful to you, a star on GitHub helps other Crystal developers find it.

## Hello, contract

```crystal
require "azu"

module Hello
  include Azu
end

struct GreetRequest
  include Azu::Request

  getter name : String

  validate name, size: 2..30, message: "must be 2 to 30 characters"

  def initialize(@name = "")
  end
end

struct GreetResponse
  include Azu::Response

  def initialize(@name : String)
  end

  def render
    {message: "Hello, #{@name}!"}.to_json
  end
end

struct GreetEndpoint
  include Azu::Endpoint(GreetRequest, GreetResponse)

  get "/hello"

  def call : GreetResponse
    content_type "application/json"
    GreetResponse.new greet_request.name
  end
end

Hello.start
```

Put this in `hello.cr`, with a `shard.yml` next to it, and install:

```yaml
name: hello
version: 0.1.0
crystal: ">= 1.22.1"
dependencies:
  azu:
    github: azutoolkit/azu
    version: ~> 1.6
```

```bash
shards install
crystal run hello.cr
curl "http://127.0.0.1:4000/hello?name=Ada"
# {"message":"Hello, Ada!"}

curl -H "Accept: application/problem+json" "http://127.0.0.1:4000/hello?name=A"
# {"type":"about:blank","title":"Validation Error","status":422,"detail":"The request could not be processed due to validation errors.","errors":{"name":["must be 2 to 30 characters"]},"instance":"/hello"}
```

`call` never ran for the second request: the contract failed first. The [getting started tutorial](docs/tutorials/getting-started.md) builds this out step by step.

## Get started in 5 minutes

The [Azu CLI](https://github.com/azutoolkit/azu_cli) generates a working app. You need Crystal 1.22.1 or newer with `shards`, a C toolchain, and the development libraries Crystal and the CLI link against (on Debian or Ubuntu: `build-essential libreadline-dev libevent-dev libssl-dev libxml2-dev libyaml-dev libgmp-dev libsqlite3-dev`).

```bash
git clone https://github.com/azutoolkit/azu_cli && cd azu_cli
shards install
make install PREFIX=$HOME/.local         # builds `azu` into ~/.local/bin (put it on your PATH)
cd ..

azu new blog --db sqlite --no-joobq --yes   # a project, with its shards installed
cd blog
azu generate scaffold Post title:string body:text
azu db:setup                             # creates the SQLite database and runs the migration
azu dev                                  # builds, serves, and rebuilds when you change code
```

The first `azu dev` build takes a minute or so. Installing with a `PREFIX` you own keeps `bin/` and `lib/` of the clone from becoming root-owned, which a plain `sudo make install` (it rebuilds, as root) would do.

Open <http://localhost:4000/posts>. The scaffold gave you a model, a migration, request contracts, endpoints, pages, templates and CSRF-protected forms, named `Blog::Posts::CreateEndpoint`, `Blog::Posts::CreateRequest` and so on. `azu routes` lists them with their contract types.

```text
blog/
├── src/
│   ├── blog.cr          # the app: handlers, CSRF, configuration
│   ├── server.cr        # Blog.start
│   ├── endpoints/       # Endpoint(Request, Response)
│   ├── requests/        # contracts and validation
│   ├── pages/           # responses that render templates
│   ├── models/          # CQL models
│   ├── db/              # schema.cr and migrations/
│   └── channels/ components/ services/ middleware/
├── public/              # static files and Jinja templates
├── spec/
└── .env                 # PORT, CSRF_SECRET (git-ignored)
```

`azu new` uses SQLite unless you pass `--db postgresql` or `--db mysql`, so the first app needs no database server. All commands are in the [CLI reference](https://github.com/azutoolkit/azu_cli/blob/master/CLI_REFERENCE.md).

## A tour

**Contracts are checked before your code.** A request that fails validation never reaches `call`: bad values get a `422` problem document, a request that cannot be built at all gets a `400`. See [Handle validation errors](docs/how-to/validation/handle-validation-errors.md).

**Methods can make promises too.** `require "azu/contract"` adds three lines to any type: `expects` is checked before a call, `ensures` after it, and `invariant` after every method that has a contract:

<!-- prelude -->
```crystal
require "azu/contract"

class Account
  include Azu::Contract

  getter balance : Int32 = 10

  expects(:withdraw) { amount > 0 }
  ensures(:withdraw, old: balance) { |left, was| left == was - amount }
  invariant { balance >= 0 }

  def withdraw(amount : Int32) : Int32
    @balance -= amount
  end
end
```

A broken promise raises `Azu::Contract::Violation`, and the log names the contract and the values it saw:

```crystal
account = Account.new
account.withdraw(3) # => 7

account.withdraw(-1)
# raises Azu::Contract::Violation:
# Account#withdraw expects amount > 0 did not hold

account.withdraw(50)
# raises Azu::Contract::Violation:
# Account invariant balance >= 0 (after #withdraw) did not hold
```

It works on an endpoint's `call` as well, `Azu::Contract.check` tests an endpoint with cases made from its request's `validate` rules, and the text of every promise can be pinned in a lockfile, so loosening one shows up in review. Contracts check the calls that run; they do not prove a method correct. See [Guard behavior with contracts](docs/how-to/testing/guard-behavior-with-contracts.md).

**Links and forms follow your routes.** Each endpoint generates template helpers from its verb and type, so renaming a route updates every link:

```jinja
{{ link_to_get_posts_show("Read it", id=post.id) }}
{{ form_for_patch_posts_update(id=post.id) }}
  {{ csrf_field() }}
  ...
{{ end_form() }}
```

**Spark components keep state on the server.** The browser sends events over a WebSocket and gets back only the HTML that changed:

```crystal
class Counter < Azu::Spark::Component
  mountable

  prop label : String = "Clicks"
  state count : Int32 = 0

  event def increment(by : Int32 = 1) : Nil
    self.count += by
  end

  def render
    div class: "counter" do
      h2 "#{label}: #{count}"
      button "+1", **spark_click(:increment)
      button "+10", **spark_click(:increment, by: 10)
    end
  end
end
```

**Channels, pub/sub and presence.** Topics work in one process or across many through Redis:

```crystal
class RoomChannel < Azu::Channel
  include Azu::Presence::Tracked

  ws "/rooms/:room"

  def on_connect
    subscribe room
    presence_updates room # joins and leaves reach this socket
    track_presence room, params["user"]
  end

  def on_message(message : String)
    broadcast room, message
  end

  def on_binary(binary : Bytes)
  end

  def on_ping(message : String)
  end

  def on_pong(message : String)
  end

  def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
  end

  private def room : String
    "room:#{context.request.path_params["room"]}"
  end
end
```

**A test client that goes through the real router.** No socket, the whole handler chain:

```crystal
require "azu/testing"

client = Azu::Testing::Client.new
response = client.get "/hello", params: {name: "Ada"}
response.status_code        # => 200
response.json["message"]    # => "Hello, Ada!"
```

**OpenAPI from the contracts.** The document is built from your `Endpoint(Request, Response)` types, so it is generated from your types and cannot go stale:

```crystal
info = Azu::OpenAPI::Info.new("Hello API", "1.0.0")
puts Azu::OpenAPI.document(Azu::App.default, info).to_json(pretty: true)
```

**Shared browser and terminal diagnostics.** `azu dev` can consume the same health, latency, cache, component, and tracing snapshot as the browser. Older telemetry fields remain compatible; optional session and mailer adapters report metadata only. See [development telemetry](docs/reference/dev/azu-dev.md#shared-terminal-dashboard).

**A dashboard while you develop.** `require "azu/dev"` adds routes, configuration, logs and timings at `/dev-dashboard`, and with CQL every query tied to its request, with N+1 detection. See the [tutorial](docs/tutorials/getting-started.md#5-the-development-dashboard).

## Everything in the box

Features marked *opt-in* need their own `require`. The [full list](docs/explanation/features.md) has a sentence and a link for each.

| Area | What you get | Learn more |
|---|---|---|
| Routing | Typed endpoints, segment-tree router, `scope`, `mount`, apps as values (`Azu::App`) | [Router](docs/reference/api/router.md), [App](docs/reference/api/app.md) |
| Contracts | `Azu::Request` with validation rules, typed params, uploads, `422` problem documents | [Request](docs/reference/api/request.md) |
| Runtime contracts | `expects`, `ensures` and `invariant` on any method, property cases from `validate` rules, a lockfile of promises (*opt-in* `azu/contract`) | [Runtime contracts](docs/reference/api/contracts.md) |
| Responses | Content negotiation, streaming and server-sent events, error classes and pages | [Response](docs/reference/api/response.md), [Streaming](docs/reference/api/streaming.md) |
| Real-time | Channels, `PubSub` (memory or Redis), presence, Spark live views | [Channel](docs/reference/api/channel.md), [Presence](docs/reference/api/presence.md), [Spark](docs/explanation/spark-live-views.md) |
| Templates | Jinja (Crinja), preloaded at boot outside development, form, link, asset, date, number, HTML and i18n helpers | [Helpers](docs/reference/templates/helpers.md) |
| Security | Authentication, access rules and policies, CSRF, security headers, CORS, throttling, IP spoofing guard, session seam, secrets | [Auth](docs/reference/api/auth.md), [Handlers](docs/reference/handlers/built-in.md), [Env](docs/reference/configuration/env.md) |
| Mail, files and jobs | Mailers and inbound mail (*opt-in* `azu/mail`, `azu/mailbox`), files on disk, S3 or Google Cloud Storage (*opt-in* `azu/storage`), a JoobQ bridge (*opt-in* `azu/joobq`) | [Mail](docs/reference/api/mail.md), [Storage](docs/reference/api/storage.md), [Jobs](docs/reference/api/joobq-bridge.md) |
| AI | Endpoints as MCP tools (*opt-in* `azu/mcp`), agents as principals, typed answers from a model (*opt-in* `azu/ai`), durable runs with approvals (*opt-in* `azu/runs`) | [MCP tools](docs/reference/api/mcp.md), [AI](docs/reference/api/ai.md), [Runs](docs/reference/api/runs.md) |
| Operations | Memory and Redis cache, static files, compression, health check, request ids, graceful shutdown, HTTP/2 (*opt-in* `azu/http2`) | [Cache](docs/reference/api/cache.md), [Shutdown](docs/how-to/deployment/graceful-shutdown.md) |
| Testing and docs | Test client (*opt-in* `azu/testing`), OpenAPI 3.1 from your contracts | [Testing](docs/reference/api/testing.md), [OpenAPI](docs/reference/api/openapi.md) |
| Development | Dashboard (*opt-in* `azu/dev`), SQL and N+1 insight (*opt-in* `azu/cql`), `.env` loading (`Azu::Env.load_all`, which generated apps call before `require "azu"`), the [CLI](https://github.com/azutoolkit/azu_cli) | [CQL bridge](docs/reference/api/cql-bridge.md), [Azu::Env](docs/reference/configuration/env.md) |

## Performance

Azu is not the fastest thing you can write in Crystal, and it does not claim to be. The repository has a [reproducible benchmark suite](benchmark/README.md) that compares it with a hand-written `HTTP::Server`, Kemal, Lucky and Athena: same machine, same responses, same load. The numbers below are one snapshot, not a promise.

Measured on 2026-12-15 (UTC): Azu 1.5.3 at commit 8af4666 (a clean tree) with CQL 1.1.2, Kemal 1.15.0, Lucky 1.5.0, Athena 0.23.0, crystal-sqlite3 0.24.0, Crystal 1.22.1 (`--release`). The machine is a 4 vCPU cloud virtual machine with the servers on two CPUs and the load generator on the other two; wrk with 64 connections, median of 5 runs of 10 seconds. Each cell is requests per second as a percentage of the baseline in the same scenario (122,508 req/s on plaintext), a hand-written `HTTP::Server`. Because server and load generator share one virtual machine, the percentages are the result, not the absolute requests per second.

| Scenario | Azu (default stack) | Azu (minimal stack) | Kemal | Lucky | Athena |
|---|---:|---:|---:|---:|---:|
| plaintext | 85 | 97 | 82 | 80 | 45* |
| JSON | 84 | 94 | 77 | 72 | 45 |
| 100 parameterized routes | 83 | 89 | 68 | 76* | 48 |
| template | **55** | **51*** | 85 | 50 | 75 |
| one SQLite row | 76 | 82 | 73 | 70 | 51 |
| 20 SQLite rows | **83** | **85** | 95 | 91 | 82 |

\* the repetitions disagreed by more than 5 %, so treat the cell as indicative. The WebSocket scenario is left out: Lucky and Athena have no WebSocket support, and for the others the load generator was the limit (about 340,000 deliveries per second each), so it says nothing about who is faster.

Good to know when you read it:

- **Two Azu columns.** The default stack runs `RequestId`, `SecurityHeaders` and `Static` on every request and sends seven more headers (421 bytes on the wire for plaintext instead of 102). The minimal stack is the router, the endpoint, `Rescuer` and the small `App::Scope` wrapper every `Azu::App` puts in front of the chain, so the gap between the columns is what that default middleware costs: about 12 points on plaintext, 10 on JSON, 6 on routing and one SQLite row, 2 on 20 rows. On templates the two columns are within the noise of each other.
- **Templates are still the weak spot, by less.** Jinja (Crinja) templates are parsed once at boot but interpreted on every render; Kemal, Athena and the baseline run ECR the compiler turned into plain code. With the same compiled ECR template in the Azu app, the scenario measured 91 % (default stack) and 96 % (minimal). This row compares template systems, not routers.
- **The ORM costs something.** Azu is the only app going through an ORM (CQL 1.1.2); the others call SQLite directly. With raw SQLite in the same Azu app the 20 row scenario measured 93 to 96 % instead of 83 to 85 %, and the one row scenario 83 to 88 % instead of 76 to 82 %.
- **Do not compare with older snapshots.** The previous one (Azu 0.5.123, October 2026) ran on another machine with other versions of everything, the compared frameworks included. Azu 1.5.2, 1.5.3 and CQL 1.1.2 cut allocations in template rendering, the default stack, parameter handling and SQLite row mapping, and the template and 20 row cells are where that should show, but how much of a cell's change is that work and how much is the machine cannot be told from two runs on two machines.
- One shared VM is noisy. Compare these numbers with each other, never with numbers from another machine, and read differences of a few points as nothing.

For allocation-sensitive APIs, `Azu::Response::Json.new({message: "Hello, World!"})` serializes directly to buffered HTTP IO. The [request-path performance guide](docs/explanation/request-path-performance.md) covers typed endpoints, multi-core configuration, measurements and streaming trade-offs.

### On PostgreSQL

The two database scenarios again, against PostgreSQL 16.15 instead of SQLite (2026-12-16, Azu 1.5.4 at commit 0c89a85, CQL 1.1.2, crystal-pg 0.32.0, same machine and load). The baseline, Kemal, Lucky and Athena use crystal-pg; Azu goes through CQL, which talks to PostgreSQL with its own driver. Each cell is a percentage of the baseline on crystal-pg (32,144 req/s for one row, 25,233 for 20).

| Scenario | Azu (default stack) | Azu (minimal stack) | Kemal | Lucky | Athena |
|---|---:|---:|---:|---:|---:|
| one PostgreSQL row | 109 | 110 | 98 | 96 | 88 |
| 20 PostgreSQL rows | **83** | **83** | 99 | 98 | 84* |

- **The database is most of this measurement.** PostgreSQL ran with its default settings on the same two CPUs as the app, over TCP on localhost without TLS, behind a pool of four connections per app. The frameworks sit closer together than on SQLite because they mostly wait for the same database. (Roughly, and across two sessions: the baseline served about 40 % as many one-row requests as on SQLite the day before, and about 76 % as many 20-row requests.)
- **109 % is the driver, not the framework.** crystal-pg sends the statement to be parsed on every execution; CQL's driver prepares it once per connection and reuses it. So for the baseline, Kemal, Lucky and Athena PostgreSQL parses and plans every request, on the CPUs it shares with the app, and for the Azu columns it does not. With CQL on crystal-pg the same Azu app measured 103 %, and with crystal-pg and no ORM 98 to 102 %. Read the one-row cells as "level with the others, plus what a prepared statement saves".
- **20 rows: the ORM path is behind, as on SQLite.** The same Azu app measured 91 % with CQL on crystal-pg and 98 to 100 % with crystal-pg and no ORM. About half of the gap goes away without the ORM's row mapping; the other half appears when CQL's own driver replaces crystal-pg, although that driver saves the parse. We did not look into why.
- **Nobody else uses an ORM here, by our choice.** Lucky has one for PostgreSQL (Avram), but its app keeps the raw queries it uses on SQLite, so Azu is still the only app paying for an ORM.
- **The tail latencies are odd, and unexplained.** Every app that calls crystal-pg through crystal-db directly, the baseline included, reported a median near 0.2 ms and a 99th percentile near 197 ms: with 64 client connections, some were served quickly and the rest waited. The three Azu builds that go through CQL did not show it (median 1.7 to 2.7 ms; 99th percentile 8 to 42 ms for one row, 35 to 111 ms for 20), including the one on crystal-pg, so the cause is in how the query reaches the pool and not in the driver or the pool size. That the Azu app measured 103 % with CQL on crystal-pg and 98 % with no ORM on the same driver suggests the direct path, the baseline's included, loses throughput to it as well. wrk's percentiles are partly synthetic (see the benchmark README), so treat this as an observation to reproduce.

Snapshot: [report](benchmark/snapshots/2026-12-16-v1.5.4-cql1.1.2-postgres16-cr1.22.1.md) and [JSON](benchmark/snapshots/2026-12-16-v1.5.4-cql1.1.2-postgres16-cr1.22.1.json); `scripts/bench.sh --postgres` runs it. The commit the snapshot names was on the pull request's branch; the apps on master are the same but for comments.

The raw snapshot is committed: [report](benchmark/snapshots/2026-12-15-v1.5.3-cql1.1.2-cr1.22.1.md) and [JSON](benchmark/snapshots/2026-12-15-v1.5.3-cql1.1.2-cr1.22.1.json) (its app table still labels Kemal "1.9.0", the label the manifest had during the run; the shard list above it shows the 1.15.0 that was measured). To reproduce on your own machine, run `scripts/bench.sh`; method, fairness rules and known confounds are in [benchmark/README.md](benchmark/README.md).

## Documentation

- **New here?** [Getting started](docs/tutorials/getting-started.md), then [Building a user API](docs/tutorials/building-a-user-api.md).
- **Doing a task?** [How-to guides](docs/README.md#how-to-guides).
- **Looking something up?** [Reference](docs/README.md#reference).
- **Want the why?** [Concepts](docs/README.md#concepts), starting with [Everything in the box](docs/explanation/features.md).
- **Want running code?** [Examples](docs/examples.md): the apps in `playground/` and how to start them.
- **Upgrading?** [Migrate to 1.0](docs/how-to/migrate-to-1.0.md), [Migrate to 0.6](docs/how-to/migrate-to-0.6.md) and [breaking changes](docs/reference/breaking-changes.md).

## Status and compatibility

- Azu is 1.x. Every break is written down in [breaking changes](docs/reference/breaking-changes.md): read it before you move to a newer minor version.
- Crystal 1.22.1 or newer. CI runs 1.22.1 (the oldest supported version) and the latest release.
- Redis is optional for Azu: it backs the cache, pub/sub and presence when you want them shared between processes. The JoobQ job queue that `azu new` includes by default does need it (`--no-joobq` leaves it out).
- Databases go through [CQL](https://github.com/azutoolkit/cql) (`azu/cql` needs cql 0.0.609 or newer, see the [CQL bridge page](docs/reference/api/cql-bridge.md)). The end-to-end checks of generated apps run on SQLite; PostgreSQL apps are only booted in CI.
- Most Crystal examples in this README and in the docs are compiled in CI against the code in this repository; the ones that need another shard or another file are marked as fragments and are not.

## Contributing

Bug reports and pull requests are welcome. [Contributing setup](docs/contributing/setup.md) covers building and testing; [standards](docs/contributing/standards.md) covers style. Run `crystal spec` and `crystal tool format --check src spec` before you push.

Questions, design ideas, or something you built with Azu? Come say hi on the [Azu Discord](https://discord.gg/Br2GMGpnbH). Bugs still go in an issue so they don't get lost in chat.

Found a vulnerability? Please report it privately as [SECURITY.md](SECURITY.md) describes, not in a public issue.

## License

MIT, see [LICENSE](LICENSE). Created by [Elias J. Perez](https://github.com/eliasjpr) and the [contributors](https://github.com/azutoolkit/azu/graphs/contributors).
