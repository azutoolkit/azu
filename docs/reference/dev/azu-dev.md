---
description: "What `require \"azu/dev\"` adds: the dev dashboard and performance monitor handlers, the metrics they share, the reporters, and the profiler, memory leak detector and benchmark helpers."
---

# Dev tools

`require "azu/dev"`, after `require "azu"`, loads Azu's development tooling: `Handler::DevDashboard`,
`Handler::PerformanceMonitor`, the `PerformanceMetrics` store they share, the reporters, and `DevelopmentTools`
(profiler, memory leak detector, benchmarks). `require "azu"` alone loads none of it: core reports cache and component
events through `Azu::Instrumentation`, which costs a nil check while nothing subscribes. Compiling with
`PERFORMANCE_MONITORING=true` in the compiler's environment, or with `-Dperformance_monitoring`, makes `require "azu"`
load `azu/dev` as well. This is development tooling, not production monitoring: the numbers live in the memory of one
process, and the dashboard serves in development only.

```crystal
require "azu"
require "azu/dev"

module MyApp
  include Azu

  configure do |config|
    config.performance_enabled = true # what PERFORMANCE_MONITORING=true sets
  end
end

monitor = MyApp.config.performance_monitor.not_nil! # the one shared monitor
dashboard = Azu::Handler::DevDashboard.new           # shows monitor.metrics
dashboard.metrics.same?(monitor.metrics)             # => true
```

[Use the dev dashboard](../../how-to/performance/use-dev-dashboard.md) puts both in an app's handler chain.

## API

### `Handler::DevDashboard`

`Azu::Handler::DevDashboard.new(path = "/dev-dashboard", metrics = nil, log = Azu::CONFIG.log, queries = QueryStore.instance, errors = ErrorStore.instance, jobs = JobStore.instance)`

| Parameter | Type | Default | Meaning |
| --- | --- | --- | --- |
| `path` | `String` | `"/dev-dashboard"` (`DEFAULT_PATH`) | Where the page is served; the SQL editor posts to `{path}/sql` |
| `metrics` | `PerformanceMetrics?` | the metrics of `Azu::CONFIG.performance_monitor`, else a new empty store | The request, cache and component numbers the page shows. Read once, when the handler is built |
| `log` | `::Log` | `Azu::CONFIG.log` | Receives rendering errors and the "metrics cleared" line |
| `queries` | `QueryStore` | `QueryStore.instance` | The store `?clear=true` empties and whose `adapter` the Browse section uses. The Database tab itself always reads `QueryStore.instance` |
| `errors` | `ErrorStore` | `ErrorStore.instance` | The server errors of the Errors tab |
| `jobs` | `JobStore` | `JobStore.instance` | The background jobs of the Jobs tab (filled by [`azu/joobq`](../api/joobq-bridge.md)) |

`path`, `metrics`, `queries`, `errors`, `jobs` and `log` are getters. While it serves, the handler answers:

| Request | Answer |
| --- | --- |
| `{path}`, any method | `200`, `text/html; charset=utf-8`: the whole dashboard as one document (inline CSS, script and icons; it loads nothing from elsewhere) |
| `GET {path}?clear=true` | Clears `metrics`, `queries`, `errors`, `jobs`, the kept mail deliveries, inbound mail events and file operations, the traces and what the map saw, then `302` with `Location: {path}` and an empty body |
| `POST {path}/sql`, `POST {path}/data` | The SQL editor and the rows of a table: see [Database dashboard](../database-dashboard.md#browse-the-rows) |
| `POST {path}/cql`, `POST {path}/tasks/run`, `GET {path}/tasks/runs/<id>` | The CQL and task runners: see [Tools](#tools) |
| `POST {path}/settings`, `POST {path}/features`, `POST {path}/panels/run` | Show or save a setting, create or switch a flag, and a button of a panel: see [Settings and flags](#settings-and-flags) |
| `GET {path}/csrf.json` | The CSRF header and a token for the REST client, both `null` when the app has no CSRF handler |
| `GET {path}/errors.json`, `GET {path}/errors/<id>`, `GET {path}/errors/<id>.json` | The kept errors: see [Debug exceptions](../../how-to/errors/debug-exceptions.md#find-every-error-in-the-dev-dashboard) |
| `GET {path}/mail/preview?name=<preview>` | One [mail preview](../api/mail.md#azumailpreview); `part=text` shows its text, `part=body` is its HTML body alone |
| `GET {path}/mailbox/mail?id=<id>` | One [inbound mail](#inbound-mail-by-hand), for a browser on this machine; `part=text` shows its text, `part=body` is its HTML body alone |
| `POST {path}/mailbox/receive`, `POST {path}/mailbox/again` | Processes a mail written in the Mailbox tab, or a kept one again |
| `GET {path}/catalog.json` | The [catalog](#catalog) |
| `GET {path}/catalog/box?name=tables/orders` | [One box of the architecture map](#one-box-of-the-map) as a page; `box.json` as JSON |
| `GET {path}/example.json?method=&path=` | What the REST client fills in for a route |
| `GET {path}/mermaid.js` | The library that draws the middleware chart, so nothing is loaded from outside the app |
| `GET {path}/traces.json` | The kept [traces](#traces), newest first, without their operations |
| `GET {path}/traces/<id>`, `GET {path}/traces/<id>.json` | One [trace](#traces); `404` when it is no longer kept |
| Any other path | Passed to the next handler |

These pages need a `Host` that is an IP address, `localhost` or a name under `.localhost`; any other name gets `403`
(see [Access](#behavior)). The SQL editor, the rows and the runners ask for more.

An exception while rendering is logged and answered with `500`, `text/plain`, `Dashboard Error: <message>`.

These tabs show the opt-in subsystems when the app loads them:

| Tab | Shows | Source |
| --- | --- | --- |
| Mail | The last 100 deliveries of [`azu/mail`](../api/mail.md), newest first: time, mailer, transport, number of recipients, outcome, duration and the error's class. Never an address, a subject or a body. The count next to the tab is the failed deliveries. Below them, the app's [previews](../api/mail.md#azumailpreview), each on a page of its own | `Dev::MailStore.instance` (200 kept), filled from `Instrumentation.on_mail` in development |
| Storage | The services [`azu/storage`](../api/storage.md) knows, how many files the tables of [`azu/storage/cql`](../api/storage-records.md) hold, their size, how many are variants and how many are attached to nothing (counted once a minute), the programs that variants, previews and analysis need and whether they are installed, and the last 100 uploads, downloads, deletions, variants, previews and analyses: time, service, size, outcome, duration and the error's class. Never a key, a file name or an address. The count next to the tab is the failed operations | `Dev::StorageStore.instance` (200 kept), filled from `Instrumentation.on_storage` in development |
| Mailbox | The mail others send, kept by [`azu/mailbox/cql`](../api/mailbox.md#keep-mail): how many mails have each status, the routes in order (what each takes in words, such as "an address", and its mailbox), the 50 newest mails (id, time, provider, status, mailbox, size) and what happened in this process. It says when there is no route, when mails are not queued, and when some wait for too long. It [opens, writes and runs](#inbound-mail-by-hand) a mail. The tab itself has never an address, a subject or the pattern of a route. A worker is another process, so its work shows within a minute. The count next to the tab is the mails that failed here | `Dev::MailboxStore.instance` (200 kept), filled from `Instrumentation.on_inbound_mail` in development, and the database |
| Features | Every flag of [`azu/features`](../api/features.md): on or off for a request without a scope, what decides it (`environment`, `switch`, `rollout` or `default`), the rollout percentage, the default and how many scopes have a switch of their own. It [switches and creates flags](#settings-and-flags) | `Instrumentation.feature_flags`, set by `azu/features` |

### Inbound mail by hand

The Mailbox tab does three things with [inbound mail](../api/mailbox.md), so you can try a mailbox without a mail provider:

| Action | What happens |
| --- | --- |
| **Receive it** | Keeps the mail you wrote (from, to, subject and text, or a whole pasted message of up to 1 MB) with the provider `dashboard`, and has its mailbox process it before the answer comes. No job is queued. The same pasted message a second time is not processed: run the kept one again |
| **Run again** | Has the mailbox process a kept mail once more, also a delivered or bounced one. A mail that is being processed is left alone |
| **Open** | Shows the mail on a page of its own: headers, text, the names and sizes of its files, and its HTML in a sandboxed frame that runs no script and loads nothing from elsewhere, so its sender does not learn that you opened it. Pictures inside the message are shown up to 5 MB in all |

This runs your code on the app's database. When `MAIL_URL` really sends, the tab says so and asks first, since an answer of your
mailbox reaches the sender you wrote. What the mailbox raised is shown to you there; the log has its class only.

Opening a mail needs a browser on the machine that runs the app, at `localhost` or a loopback address; the two actions also need
the dashboard's own page (see [Access](#behavior)).

### Tools

These tabs act on the running app. What is typed and shown in them survives the live refresh.

**CQL Runner** runs Crystal CQL against the attached database (`Azu::CQL.attach`): an expression such as
`User.where(name: "Ada")`, or several lines, of which the last value is shown. Records, named tuples and hashes show as
a table of at most 200 rows, anything else as text, followed by what the snippet printed and the SQL it ran.

* The editor colours Crystal and checks the **syntax** while you type, underlined at its place, without compiling.
* **Check** (Ctrl/Cmd+Shift+Enter) also looks at names and types: it compiles the snippet with the app's models and runs
  nothing. It takes seconds, as the compile before a run does. An error is underlined, and a name the compiler proposes
  is a click away.
* Suggestions come as you type, or with Ctrl+Space: models, query methods and the model's scopes along a chain, columns
  in `where(` and `order(`, relations in `preload(` and `joins(`. They follow a chain that starts at a model or at a
  variable assigned from one; a block's argument gets none. They come from the running app, so a new model shows up
  after a restart, while Check and Run read the files as they are now.
* Enter keeps the line's indentation. Tab takes a suggestion, and otherwise leaves the editor.
* **Explain** and **Explain analyze** run the snippet too, and show the database's plan for each `SELECT`, `INSERT`,
  `UPDATE`, `DELETE` and `WITH` it sent, with the values it sent. They never commit, whatever "Commit changes" says.
  Statements with the same SQL show one plan and how often they were sent, and at most 20 plans are shown.
* **Explain analyze** gives real times, rows and buffers on PostgreSQL, for which it runs each read a second time: a
  `SELECT` that calls `nextval` or a function that writes does so twice. A write gets its plan without times, and so does
  every statement on SQLite and MySQL.
* The snippet runs in a transaction that is **rolled back unless "Commit changes" is on**. An error or a timeout always
  rolls back. This covers the attached schema only: mail, jobs, files, Redis or a second database keep what was done to
  them, and MySQL commits DDL whatever the transaction does.
* Crystal has no eval, so every run compiles a small program: tens of seconds the first time, some seconds after that. It
  needs the `crystal` compiler on the app's `PATH` and the source of the app and its shards; the tab says what is
  missing. Compiling may take 120 seconds and running 30, and one snippet is checked or run at a time.
* The program loads the files of `config.cql_runner.requires`, relative to the directory the app runs in. The default is
  the layout `azu new` writes: `src/initializers/cql_config.cr`, `src/db/schema.cr` and `src/models/**`. Never list the
  file that starts the server.
* It is a process of its own, so an in-memory SQLite database (`sqlite3::memory:`) is empty there. Snippets and the
  compiler's cache are kept in a private directory under `$XDG_CACHE_HOME` or `~/.cache`; the snippet is deleted after
  the run.

**REST Client** sends a request from the browser to this app, through its real handler chain, so it also shows up in the
Requests tab. Choose a route from the list beside it, or press the arrow next to one on the Routes tab:

* Its path, query and body are **filled in from the request contract**: names, types and `validate` rules decide the values, and a
  `GET` takes its fields in the query. The list next to the address has more examples: every field, only the required ones, or
  without the required ones, which should be refused.
* **Params** and **Headers** are rows; untick one to leave it out. **Body** is an editor with colours that underlines a mistake
  in the JSON and suggests the fields of the contract. "Format" indents it.
* **Sign in** sends the request as a person with a name, roles and scopes, filled in from the endpoint's `requires:`. azu's own
  access rules see that person as the request's principal.
* The **response** shows as it arrives. JSON gets colours, line numbers and parts to fold, and its numbers stay as they were sent. An
  HTML page has a preview, in which no script runs.
* The last requests are listed above the routes. The browser keeps their path, query and body, never their headers or who signed in.
* `Ctrl`/`Cmd` + `Enter` sends. A browser does not let a page set `Cookie`, `Host` or `Origin`: use "Copy as curl" for those.

An app that keeps people in a session of its own says how to sign one in. The block gets the request and the name:

<!-- skip -->
```crystal
require "azu"
require "azu/dev"

Azu::Dev.sign_in do |context, name|
  Session.session.current_session.user_id = User.find_by!(email: name).id
end
```

Signing in works in development, for the dashboard's own page on the same machine, and nowhere else. Put
`Handler::DevDashboard` before `Handler::Authentication`, and after the handler that opens the session if the block uses it.

**Task Runner** lists and runs [the app's tasks](../api/tasks.md), with a field for each argument.

* A task runs in a fiber of the app, under the configuration of the app being served, one run of a task at a time. Its
  SQL is tagged with the task in the Database tab.
* What it prints shows as it comes, up to 256 KB. A plain `puts` goes to the terminal. An exception marks the run failed.
  The last 20 runs are kept.
* A run cannot be stopped, and one that computes without waiting for IO holds up the app's requests.
* `Azu::Dev.task` is an older name for defining a task of the app. It still works.

### Settings and flags

**Config** lists the app's settings: what `.env.example`, the `.env` files and the app's code name, with where each value comes
from. A value that looks like a secret is hidden until you press "Show", one at a time.

* **Change** writes the value to `.env.local`, or `.env`. Both are written only when git ignores them, with access for you
  alone, and other lines stay as they are. A file that git tracks is refused.
* **Generate** makes a random value for a secret.
* The running app read its settings when it started, so a change counts from its next start. `azu dev` restarts by itself.
* A variable that the shell set wins over the files. Names that change how programs run, such as `PATH`, are refused.

**Features** lists the flags of [`azu/features`](../api/features.md) and switches them for everyone. **New flag** defines one in the running app and
adds its line to `src/initializers/features.cr`, so it is there after a restart: commit that file.

**A tab of your own**, or of a library, is a class and one call:

```crystal
require "azu"
require "azu/dev"

class QueuePanel < Azu::Dev::Panel
  def content : Nil
    card "Queue", "clock" do
      paragraph "3 jobs wait"
      action_button "Empty it", "empty", confirm: "Drop every waiting job?"
    end
  end

  def perform(action : String, value : String) : String
    return super unless action == "empty"
    "Emptied"
  end
end

Azu::Dev.panel("queue", "Queue", "What waits, and who waits for it", group: "Tools") { QueuePanel.new }
```

* `content` has the Markup DSL, which escapes every value, and the dashboard's widgets: `card`, `data_table`, `badge`,
  `facts`, `kpi`, `code_block`, `empty_state`, and `part_tabs`, which gives the panel parts of its own. A new panel is made for each page and each live refresh, so read the data
  in there. A panel that raises shows the error in its own tab.
* `count` is the small number next to the tab's label.
* `action_button(label, action, value, confirm:)` calls `perform` and shows the sentence it returns; raise
  `Azu::Dev::Panel::Refused` to say why not. Start long work in a fiber or a process and return: the request waits.
* `action_field(name, label, action)` is a text field with a button: `perform` gets what was typed. Check it there too.
* `workflow(id, description, steps, moving:)` draws `FlowStep`s from top to bottom, with a rocket at the current one. Give
  the step that is being done `running: true`: while there is one the page asks for news every other second, for as long as
  something changes at least every two minutes. Pass `moving:` when work goes on between two steps too. *Replay* plays
  the steps again. A new `description` is a new workflow; with the same one a refresh animates what changed.
* An id has lower-case letters, digits and dashes, is taken once, and is not one of the built-in tabs'; otherwise `Azu::Dev.panel` raises `ArgumentError`.
* `remote: true` also shows the panel on the [remote dashboard](remote-dashboard.md) of a deployed app, where its buttons do
  nothing. Say it only when `content` shows no secret and nobody's data: Azu cannot clean what your code draws.

The runners, the panels' buttons, [inbound mail by hand](#inbound-mail-by-hand), signing in, and what changes a setting or a flag answer only the dashboard's own page in a browser on the machine that runs the
app: a loopback client, a loopback `Host` (`localhost`, `*.localhost`, `127.0.0.1`, `[::1]`), the same origin and no
address of another machine in `X-Forwarded-For` or `Forwarded`. Everyone else gets `403`. That includes a browser outside
the container the app runs in.

### `Handler::PerformanceMonitor`

`Azu::Handler::PerformanceMonitor.new(metrics = PerformanceMetrics.new, log = Azu::CONFIG.log)`

For every request that passes through it, while `metrics.enabled` is true, it records into `metrics` the method, the
path with its query string, the status, the time from entering the handler to leaving it, and the GC heap size before
and after. The endpoint name is the one the endpoint left in `context.azu_endpoint` (`PingEndpoint`); a request no
endpoint served is counted under the route pattern it matched (`/files/:name`), else under `unmatched`. The request
id is the `X-Request-ID` request header; without one the monitor sets a new one on the request, which
`Handler::RequestId` then keeps.

| Method | Returns | Notes |
| --- | --- | --- |
| `stats(since : Time? = nil)` | `PerformanceMetrics::AggregatedStats` | `metrics.aggregate_stats(since)` |
| `endpoint_stats(endpoint : String, since : Time? = nil)` | `Hash(String, Float64)` | `total_requests`, `error_requests`, `error_rate`, `avg_response_time`, `min_response_time`, `max_response_time`, `p95_response_time`, `p99_response_time`, `avg_memory_usage_mb` |
| `recent_requests(limit = 50)` | `Array(PerformanceMetrics::RequestMetric)` | Oldest first |
| `enabled?`, `enabled=(value : Bool)` | `Bool` | Turns recording on and off (on when built) |
| `clear_metrics` | `Nil` | Empties `metrics` |
| `generate_report(since : Time? = nil)` | `String` | Plain text, starting with `=== Performance Report ===` |
| `log_summary_report(since = nil)`, `log_beautiful_report(since = nil)` | `Nil` | Coloured reports written to standard output; `generate_beautiful_report(since = nil)` returns the second as a `String` |
| `to_json(io : IO)` | `Nil` | `stats`, the last 50 requests, components and cache operations, `cache_stats`, `cache_breakdown`, `endpoint_breakdown` |

### `PerformanceMetrics`

`Azu::PerformanceMetrics.new(enabled = true)` is the in-memory store behind the monitor and the dashboard. All
instances share one lock, so recording from many fibers is safe.

| Method | Returns | Notes |
| --- | --- | --- |
| `aggregate_stats(since : Time? = nil)` | `AggregatedStats` | Over the requests recorded at or after `since`, by default since the store was built or last cleared (`start_time`) |
| `endpoint_stats(endpoint, since = nil)` | `Hash(String, Float64)` | As on the monitor |
| `cache_stats(store_type = nil, since = nil)` | `Hash(String, Float64)` | `total_operations`, `get_operations`, `set_operations`, `delete_operations`, `error_operations`, `hit_operations`, `miss_operations`, `hit_rate`, `error_rate`, `avg_processing_time`, `min_processing_time`, `max_processing_time`, `avg_value_size_bytes`, `total_data_written` |
| `cache_operation_breakdown(since = nil)` | `Hash(String, Hash(String, Float64))` | By operation: `count`, `error_count`, `error_rate`, `avg_time`, `min_time`, `max_time`; for `get` also `hit_rate`, for `set` also `avg_value_size` and `total_data_written` |
| `component_stats(component_type = nil, since = nil)` | `Hash(String, Float64)` | `total_components`, `mount_events`, `unmount_events`, `refresh_events`, `avg_component_age` (seconds) |
| `recent_requests(limit = 100)`, `recent_caches(limit = 100)`, `recent_components(limit = 100)` | arrays of `RequestMetric`, `CacheMetric`, `ComponentMetric` | Oldest first |
| `record_request(...)`, `record_cache(...)`, `record_component(...)` | `Nil` | What the monitor and the instrumentation hooks call; nothing is recorded while `enabled` is false |
| `clear` | `Nil` | Empties the store and resets `start_time` |
| `PerformanceMetrics.current_memory_usage` | `Int64` | `GC.stats.heap_size`, in bytes |

`AggregatedStats` has `total_requests`, `error_requests` (status 400 or above), `error_rate` (a percentage, two
decimals), `avg_response_time`, `min_response_time`, `max_response_time`, `p95_response_time`, `p99_response_time`
(milliseconds), `avg_memory_usage` and `peak_memory_usage` (heap growth per request, in MB), `total_memory_allocated`
(bytes), `start_time` and `end_time`.

### Reporters

Every reporter reads `Azu::CONFIG.performance_monitor`, the monitor of the global configuration. While it is `nil` a
report is the message `Performance monitoring is not enabled` (`{"error":"Performance monitoring is not enabled"}` in
JSON); a health check says `Performance monitoring is disabled`.

| Type | Methods |
| --- | --- |
| `LogPerformanceReporter` | `output_report(since = nil)`, `log_summary(since = nil)`, `log_health_check`, `log_hourly_report`, `log_daily_report`: coloured text on standard output |
| `JsonPerformanceReporter` | `generate_report(since = nil)`, `generate_health_check`, `generate_hourly_report`, `generate_daily_report`: a JSON `String` |
| `PerformanceReportService` | The methods of both under one object (`log_beautiful_report`, `log_summary`, `log_health_check`, `log_hourly_report`, `log_daily_report`, `generate_json_report`, `generate_json_health_check`, `generate_json_hourly_report`, `generate_json_daily_report`), plus `start_periodic_reporting(format = :log, interval = 60.seconds)` (`:json` for JSON) and `show_help` |
| `PerformanceReportScheduler` | `start_periodic_reporting(reporter, interval = 60.seconds)`: a fiber that prints `reporter.output_report` every `interval` |
| `PerformanceMonitoringManager` | `enable!`, `disable!`, `clear_metrics!`: switch or clear the shared monitor and print a line; `enabled?` |

The hourly and daily reports cover the last hour and the last day. A JSON report has the keys `timestamp`, `since`,
`performance` (`total_requests`, `avg_response_time_ms`, `error_rate_percent`, `requests_per_second`,
`memory_usage_mb`), `cache` and `monitoring`; a JSON health check has `status`, `timestamp`, `memory_usage_mb`,
`monitoring_enabled` and `recent_activity`.

### `DevelopmentTools`

| Member | Returns | Notes |
| --- | --- | --- |
| `DevelopmentTools.profiler` | `Profiler` | One per process |
| `DevelopmentTools.memory_detector` | `MemoryLeakDetector` | One per process |
| `DevelopmentTools.profile(name) { ... }` | the block's value | `profiler.profile(name) { ... }` |
| `DevelopmentTools.enable_development_mode`, `disable_development_mode` | `Nil` | The first turns the profiler on and starts memory monitoring; the second undoes both |

**`Profiler`** (`Profiler.new(enabled = false)`):

| Method | Returns | Notes |
| --- | --- | --- |
| `profile(name, capture_stack = false) { ... }` | the block's value | While `enabled`, records the block's duration and the heap size before and after; otherwise only runs the block |
| `enabled`, `enabled=(value : Bool)` | `Bool` | |
| `entries` | `Array(Profiler::ProfileEntry)` | The last 10,000 |
| `stats` | `Hash(String, Hash(String, Float64))` | Per name: `count`, `total_time_ms`, `avg_time_ms`, `min_time_ms`, `max_time_ms`, `total_memory_mb`, `avg_memory_mb`, `max_memory_mb` |
| `report` | `String` | Starts with `=== Profiler Report ===` |
| `clear` | `Nil` | |

The dashboard's Tracing tab lists the ten names with the most total time.

**`MemoryLeakDetector`**:

| Method | Returns | Notes |
| --- | --- | --- |
| `start_monitoring(interval = 30.seconds)`, `stop_monitoring` | `Nil` | A fiber that takes a snapshot every `interval` |
| `take_snapshot` | `MemorySnapshot` | `timestamp`, `heap_size`, `gc_stats` (`heap_size`, `free_bytes`, `unmapped_bytes`, `bytes_since_gc`, `total_bytes`); the last 1,000 are kept |
| `analyze_leak(start_snapshot = nil, end_snapshot = nil)` | `LeakAnalysis` | Between the first and the last snapshot by default, with the trend over the snapshots kept (below); raises `Exception` (`Not enough snapshots for analysis`) when there is none |
| `recent_snapshots(limit = 100)` | `Array(MemorySnapshot)` | |
| `report` | `String` | `No memory snapshots available` before the first snapshot |

`LeakAnalysis` has `memory_growth` (bytes), `memory_growth_mb`, `duration`, `suspected_leaks`, `sustained_growth` and
`leak_detected?`. What counts as a leak depends on what was compared:

- **`analyze_leak` without arguments** looks at the trend, because every app grows while it warms up. `leak_detected?`
  (and `sustained_growth`) is true when the heap keeps growing: over the last 10 snapshots, or the last 20, 40 and so on
  up to all of them, it grew by more than 3.3 MB in each third of that stretch, so by more than 10 MB in all. A heap that
  levels off is not a leak (after a long growth it stops counting as one once it was flat for about half as long as it
  grew), and with fewer than 10 snapshots (4.5 minutes at the default interval) nothing is. The dashboard's
  "Possible leak" badge, `leak_suspected` in the telemetry and the exception page's memory hint use this rule.
- **With a snapshot given**, the two are compared: `leak_detected?` is true when the heap grew by more than 10 MB between
  them, and `sustained_growth` is `nil`.

`suspected_leaks` names growth over 50 MB, and growth over 10 MB with more than 50 MB allocated since the last
collection. It is empty when the trend shows no leak.

**`Benchmark`**:

| Method | Returns | Notes |
| --- | --- | --- |
| `Benchmark.run(name, iterations = 1000, warmup = 100) { ... }` | `BenchmarkResult` | Runs the block `warmup` times, collects garbage, then times `iterations` runs |
| `Benchmark.compare(benchmarks : Hash(String, Proc(Nil)), iterations = 1000)` | `Array(BenchmarkResult)` | Fastest first |
| `Benchmark.load_test(url, concurrent = 10, requests = 1000, timeout = 30.seconds)` | `Hash(String, Float64)` | `requests` GETs over `concurrent` fibers: `total_requests`, `successful_requests`, `failed_requests` (any non-2xx or error), `requests_per_second`, `avg_`/`min_`/`max_response_time_ms` (successes only, `0.0` without one), `total_time_seconds`. Answers that come more than `timeout` after the start are not counted; the workers still finish their requests |

`BenchmarkResult` has `name`, `iterations`, `total_time`, `avg_time`, `min_time`, `max_time`, `std_deviation`
(nanoseconds), `memory_usage` (heap growth in bytes), `timestamp` and `ops_per_second`.

## Options

`azu/dev` adds these to `Azu::Configuration`:

| Option | Type | Default | Environment |
| --- | --- | --- | --- |
| `performance_enabled?` | `Bool` | `false` | `PERFORMANCE_MONITORING` (`true` turns it on) |
| `performance_monitor` | `Handler::PerformanceMonitor?` | built on the first call while `performance_enabled?` is true, `nil` otherwise | |
| `performance_profiling_enabled?` | `Bool` | `true` in development, `false` elsewhere | `PERFORMANCE_PROFILING` |
| `performance_memory_monitoring?` | `Bool` | `true` in development, `false` elsewhere | `PERFORMANCE_MEMORY_MONITORING` |
| `cql_runner.enabled?` | `Bool` | `true` | `AZU_CQL_RUNNER`: offer the dashboard's [CQL Runner](#tools) |
| `cql_runner.requires` | `Array(String)` | `src/initializers/cql_config.cr`, `src/db/schema.cr`, `src/models/**` | The files a snippet is compiled with, in order |
| `traces.enabled?` | `Bool` | `true` | Keep [traces](#traces), in development |
| `traces.payloads?` | `Bool` | `false` | `AZU_TRACE_PAYLOADS`: keep headers and bodies in them |
| `traces.max_body` | `Int32` | `16384` | A larger body is not kept, in bytes |
| `development_tools` | `DevelopmentTools` | | |

`performance_enabled=` and `performance_monitor=` set the first two from code. The monitor's slow-request and memory
warnings follow `PERFORMANCE_SLOW_REQUEST_THRESHOLD` and `PERFORMANCE_MEMORY_THRESHOLD`; their defaults are in
[Configuration options](../configuration/options.md#environment-variables).

## Traces

In development `Handler::PerformanceMonitor` keeps a trace of every request it sees, and a job that runs in the same
process gets one of its own. `Azu::Dev::TraceStore.instance` holds them: `traces` (newest first), `find(id)`, `clear`.

| A `Trace` has | |
| --- | --- |
| `id`, `kind` (`Request`, `Job`), `at`, `duration` in ms | |
| `method`, `path`, `endpoint`, `status`, `request_id` | For a job: `JOB`, the queue, its class, no status, and the id of the request that enqueued it |
| `error` | The class of the exception that failed the request, or the job's error |
| `spans` | Its operations: `source` (`Sql`, `Transaction`, `Cache`, `Redis`, `Component`, `Mail`, `Storage`, `Model`, `Http`), `name`, `detail`, `error`, `start` and `duration` in ms, `depth`, `repeated?`. A statement also has `statement`, itself without its values, and `caller`, the line that sent it |
| `payload` | Headers and bodies, only with `traces.payloads` |

- **Where.** The Requests tab lists them. `{path}#requests/<flag>` opens it narrowed to `5xx`, `4xx`, `slow`, `n1` or `job`.
- **How many.** The newest 200, and apart from them the newest 50 that failed or took 500 ms or more; 500 operations
  each, after which `dropped` counts. They are in memory: a restart loses them.
- **As JSON.** `{path}/traces.json` is `{"v": 1, "enabled": true, "traces": [...]}`. Each has the fields above but `spans`
  and `payload`, and in their place `operations`, `repeated` and `totals` (`source`, `count` and `duration` for each kind
  of operation). `{path}/traces/<id>.json` has everything.
- **N+1.** `repeated?` marks a `SELECT` that ran at least `database.n_plus_one_threshold` times in the trace with only its
  values changing.
- **What is not kept.** Secrets in a request's query are replaced as in the rest of the dashboard. A request the app sends
  is kept without its query, and a part of its path that looks like a key shows as `[key]`. Statements show their bound
  values only with `database.show_params`. Payloads go through the scrubbing of the
  [Flight Recorder](../api/flight-recorder.md): only JSON and form bodies are kept, and names you add to
  `Azu::FlightRecorder.recorder.scrub` count here too.
- **What is missing.** Work in a fiber the app starts, unless it runs in `Azu::RequestContext.with` with the request's id.
  What a WebSocket does after its handshake. Requests sent without `HTTP::Client`.
- **`azu dev`** gets the newest 20, with 60 operations each: names and times, no statement, cache key, path of a request
  sent or payload.

## Catalog

`Azu::Dev::Catalog.new` reads what the application declares. It runs none of its code and asks no database. The Catalog
tab shows it in parts (the map, data, background work, agents, infrastructure), and `{path}/catalog.json` answers it:

| Field | Value |
| --- | --- |
| `v` | `1`. Fields are added, not renamed |
| `endpoints`, `channels` | One entry per route: `service`, `method`, `path`, `handler`, `summary`, `access`, `fields` (`name`, `type`, `required`, `rules`), `response`, `tool`, `request_schema`, `response_schema` |
| `tables` | `name`, `columns` (`name`, `type`, `null`, `primary`, `unique`), `references` (the foreign keys), `indexes` (`columns`, `unique`; one over some rows only is left out), from `DatabaseAdapter#tables`; absent when no database integration declares any |
| `sections` | By name: `jobs` and `schedules` ([`azu/joobq`](../api/joobq-bridge.md)), `runs` ([`azu/runs`](../api/runs.md)), `mailers` ([`azu/mail`](../api/mail.md)), `tools` ([`azu/mcp`](../api/mcp.md)), and what a library adds with [`Instrumentation.catalog`](../api/instrumentation.md) |
| `schemas` | The schemas that contracts refer to as `#/components/schemas/<name>` |

- **`access`** is `public`, the endpoint's requirement in words, or `none declared`.
- **`service`** is the namespace of the handler, without the one the whole application shares.
- **`rules`** are the `validate` rules of a field as JSON Schema keywords, such as `minLength 2, maxLength 50`, and `null` when
  there are none. A rule without a JSON Schema form is not listed; an `in:` list shows as the field's type.
- **`response`** is empty for an answer that is not `JSON::Serializable`: its shape cannot be read from the type.
- **The map** draws services, not single endpoints, and at most 150 boxes; it says how many it leaves out. Dashed lines
  come from the [traces](#traces) of this process, so they need the monitor and have the same gaps. `traces.enabled = false`
  leaves the solid lines only. A table that was used but is in no schema shows as "not declared".
- **The data part** draws the tables as an entity-relationship diagram, at most 150 of them, the best connected first; the
  list under it has them all. A relation is a foreign key of the schema: a model's `belongs_to` without one draws no line. It
  is one to one when a column of the key is `unique`, or the key is the table's whole primary key, and many to one otherwise.

### One box of the map

`Azu::Dev::BoxReport` gathers what this process knows of one box, `section/name` as in `services/Orders` or `tables/orders`. It
records nothing and asks no database: it reads the catalog, the traces and what the other tabs keep. `{path}/catalog/box?name=`
is the page the map's drawer shows, and `{path}/catalog/box.json?name=` the same as JSON (`v` is `1`; a field that is absent is
not known). A box the map does not have is a 404.

| Field | Value |
| --- | --- |
| `findings` | `level` (`bad`, `warn`, `info`), `text`, and `link` to the evidence, from the dashboard's path |
| `box`, `section`, `name`, `declared` | The name that was asked for, its two parts, and `false` when the app was only seen using it |
| `counted`, `numbers` | What is counted, and `calls`, `failed`, `refused` (answers from 400 to 499), `slowest`; `p50`, `p95` and `p99` in milliseconds from 20 calls on. A request failed when it was answered with a 5xx |
| `used_by`, `reaches`, `uses` | `name` of the other box, `seen` (or declared), `note`; `reaches` are those that use it through another box, named in `through` |
| `routes` | Of a service: `endpoint` as in the catalog, `source` (the file and line of its handler), `numbers`, `uses` |
| `table`, `referrers`, `models` | Of a table: its columns, keys and indexes, the foreign keys that refer to it, and the models on it |
| `operations` | The 12 costliest statements, without their values, or the requests to a host: `count`, `total`, `slowest`, `failed`, `writes`, `callers`. `more_operations` counts the others |
| `facts`, `previews`, `failures`, `traces` | What its catalog entry says and what was counted besides, a mailer's previews, its errors, its newest and slowest traces |

- **Slow** is a p95 of 500 ms or more; for a statement, `database.slow_query_ms`.
- **"Declares no access rule"** is reported only where `config.auth.enabled` is true.
- **"No declared index"** reads the schema, not the database: an index made by hand is not known. Not on MySQL, which makes one
  for each foreign key.
- **The line of a handler** is read while the app compiles, by `azu/dev` only: a program built without it holds no path.

## Behavior

- **One shared monitor.** `config.performance_monitor` builds one `Handler::PerformanceMonitor` and returns it on every
  later call. The dashboard (built with no `metrics:`), the reporters and the cache and component hooks all use it, so it
  is the instance to put in the handler chain. A `Handler::PerformanceMonitor.new` of your own records into its own
  store, which none of them shows unless you pass it: `DevDashboard.new(metrics: monitor.metrics)`. An app built with
  `Azu::App.new` has a configuration of its own, so its dashboard needs `metrics:`.
- **Cache and component metrics.** With `azu/dev` loaded, every cache operation and live component event is recorded
  into the metrics of `performance_monitor` of the current configuration (`Azu.current_config`: the configuration of the
  app serving the request), while its `performance_enabled?` is true.
- **At start.** `App#prepare`, which `start` calls, turns the profiler on when `performance_profiling_enabled?` and starts
  memory monitoring (a snapshot every 30 seconds) when `performance_memory_monitoring?`.
- **Environment.** `Handler::DevDashboard` serves only while the configuration of the app serving the request is in
  development; elsewhere it passes every request on, and building one logs a warning. See
  [Environments](../configuration/environments.md#what-depends-on-the-environment).
- **Request data.** The dashboard's request panels read the metrics of `Azu::CONFIG.performance_monitor` (or the
  `metrics:` you pass), which exists only with `PERFORMANCE_MONITORING=true`, and that monitor must be in the handler
  chain. Without one, building the dashboard in development logs a warning, its request panels stay empty, and Overview says
  what to add.
- **Access.** The page has no login of its own. In development Azu binds `127.0.0.1` unless `HOST` or `config.host`
  says otherwise; `start` logs a warning when `CRYSTAL_ENV` is unset and the server listens on another address. Open it
  by IP address, at `localhost` or at a name under `.localhost`: any site can point its own domain name at your machine
  (DNS rebinding) and read what your browser reads, so every other name gets `403`, one from `/etc/hosts` or a tunnel
  included.
- **CSRF.** Building the dashboard adds the paths it posts to (`{path}/sql`, `data`, `cql`, `tasks/run`, `panels/run`, `settings`,
  `features`, `mailbox/receive` and `mailbox/again`) to `Handler::CSRF.exempt`, in every environment (see
  [App](../api/app.md#limits)).
- **Periodic reports** run only when `Azu::CONFIG.env` is development; elsewhere `start_periodic_reporting` does nothing.

## Limits

- The numbers are per process and in memory: a restart loses them, and several processes each keep their own.
  `PerformanceMetrics` keeps the last 10,000 requests, cache operations and component events, and the last 1,000
  timings per endpoint.
- The memory figures of requests, profiles and benchmarks are GC heap sizes, so a request's heap growth includes what
  other fibers allocated meanwhile.
- `Profiler#profile(name, capture_stack: true)` stores the placeholder `<call_stack_capture_not_implemented>`, not a
  stack.
- The reporters and `PerformanceMonitoringManager` read `Azu::CONFIG`, never the configuration of an `Azu::App.new` app.
- A periodic report cannot be stopped once started.

## See also

- [Use the dev dashboard](../../how-to/performance/use-dev-dashboard.md)
- [Monitor performance in development](../../how-to/performance/monitor-performance.md)
- [Database dashboard](../database-dashboard.md)
- [Performance design](../../explanation/architecture/performance-design.md)

## Shared terminal dashboard

`Azu::Dev::DashboardSnapshot` owns the calculations used by the browser provider and the CLI's optional `dashboard` telemetry field. `Azu::Components::DashboardDataProvider` remains a compatibility façade. The snapshot includes health insights (`health.measured` is false until a request is recorded, and the score then means nothing), p50/p99 latency, route counts, cache/component metrics, tracing summaries, profiler spans, and bounded graph series. Its memory series measures GC heap; RSS is a separate value.

`azu dev` supplies a private `AZU_TELEMETRY_SOCKET`. Export runs only in development, once a second, with a write deadline and a 1 MiB payload ceiling. Existing telemetry v1 fields are retained. The `requests` and `dashboard` fields need the monitor (`PERFORMANCE_MONITORING=true`); without it both are `null`. `AZU_APP_NAME` is the name the process reports. Use `Azu::CQL.attach { AppDB }` to supply SQL, pool, transaction, and declared-schema metadata, and the migrations the database has recorded (read again after five seconds), without adding a second CQL subscriber.

Optional application integrations can report metadata through:

```crystal
require "azu"
require "azu/dev"

Azu::Dev::IntegrationEvents.sessions("cookie")
Azu::Dev::IntegrationEvents.session("sign-in", "accepted")
Azu::Dev::IntegrationEvents.mailer("WelcomeMailer", "Static example text")
Azu::Dev::IntegrationEvents.delivery("WelcomeMailer", "delivered")
```

These APIs do nothing outside development, and ignore a value they do not know: the backend is `cookie`, `redis` or `memory`; a session event is `sign-in`, `sign-out`, `sign-up`, `created` or `expired`, with the outcome `accepted`, `rejected` or `throttled`; a delivery is `delivered` or `failed`. Record outcomes only after they are known. Cookie sessions never expose an active-session count; server-side integrations may supply an authoritative `active: count.to_i64`. Mailer previews must be static examples, not customer messages. Events retain at most 100 entries per integration and do not accept credentials, recipients, or session contents.

Deliveries made through [`azu/mail`](../api/mail.md) are exported without any of this: the mailer, the transport, the number of recipients, the outcome, the duration and the error class, never an address, a subject or a body. The app's mail previews are listed by name, with the address that shows them. With [`azu/storage`](../api/storage.md) loaded, the snapshot has the services and the newest file operations: the service, the bytes, the outcome, the duration and the error class, never a key or a file name. With [`azu/features`](../api/features.md) loaded, the snapshot also lists every flag as the Features tab shows it. With [`azu/mailbox/cql`](../api/mailbox.md) loaded it has the mailboxes, how many mails have each status and the newest events, never an address; with [`azu/runs`](../api/runs.md) the newest runs; and the newest [`Azu::LLM.call`](../api/llm.md)s with their tokens and the prompt's digest. `azu dev` draws the mail and the flags in its Mailers and Features views.

The CLI labels older or missing telemetry as unavailable, marks stale samples, and hides explicitly disabled features. Production SSH monitoring keeps its separate, sanitized read-only contract.
