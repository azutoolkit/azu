---
description: Mount the development dashboard with the performance monitor that fills it, open it, and find what each tab shows.
---

# Use the dev dashboard

Before you start: an app that uses the `include Azu` facade and runs in development (`CRYSTAL_ENV` unset or
`development`).

{% stepper %}
{% step %}
#### Mount the dashboard and the monitor

The dashboard comes with `require "azu/dev"`. It shows the numbers of the shared performance monitor,
`config.performance_monitor`, so put that instance in the handler chain too:

{% code title="src/server.cr" %}
```crystal
require "azu"
require "azu/dev"

module MyApp
  include Azu
end

handlers = Azu::App.default.default_handlers
if monitor = MyApp.config.performance_monitor # nil unless PERFORMANCE_MONITORING=true
  handlers.unshift monitor
end
handlers.unshift Azu::Handler::DevDashboard.new if MyApp.env.development?

MyApp.start handlers
```
{% endcode %}

Both go in front of the default stack: the monitor then times the whole chain, and the dashboard answers its own
requests before the logger and the monitor see them, so its page and refreshes are not counted.
{% endstep %}

{% step %}
#### Start the app with monitoring on

```bash
PERFORMANCE_MONITORING=true crystal run src/server.cr
```

Without the variable there is no monitor: the dashboard still serves, but Overview, Requests, Logs and
Tracing show no requests. Overview then says what is missing, with the lines to copy, and gives no health score.
{% endstep %}

{% step %}
#### Open it

Send a few requests to your app, then open <http://127.0.0.1:4000/dev-dashboard>.
{% endstep %}
{% endstepper %}

![The development dashboard overview](../../assets/dev-dashboard/overview-light-desktop.png)

The page refreshes itself every 15 seconds, and skips a refresh while you are busy with it: a log entry, a trace or
the command palette open, focus inside a panel, text selected, or the browser tab hidden. **Live** pauses and resumes
the refresh. Press `/` to filter the current tab, `Ctrl K` (`Cmd K` on macOS) to search routes, logs and tabs, and
the trash button to clear the recorded numbers.

## What each tab shows

| Tab | Shows | Filled by |
| --- | --- | --- |
| Overview | What needs attention, then traffic of the last minute, latency, failed requests (5xx and 4xx apart) and queries; click one of these four for the list behind it. Below, the latest failures and the slowest endpoints, beside the runtime | All of the below |
| Requests | [Traces](#see-what-a-request-did): what each request and job did, as a waterfall. Narrow them to 5xx, 4xx, slow (500 ms or more), N+1 or jobs | The monitor |
| Logs | Requests, cache operations and component events, newest first; each opens into a request and response inspector, with a link to its trace | The monitor; cache and component events while monitoring is on |
| Errors | Every server error since boot, grouped by class and the line that raised it; each opens its exception page ([Debug exceptions](../errors/debug-exceptions.md)) | `Rescuer`, in development, with or without the monitor |
| Routes | Endpoints: every registered route. Middleware: the handlers given to `start`, drawn as a [Mermaid](https://mermaid.js.org) flowchart (the request going down through each handler to the router and the endpoint, the response coming back up, with a note on what each of Azu's handlers does; Mermaid is served by the dashboard itself, and without JavaScript the same chain shows as a plain list) | The app itself |
| Catalog | A [map of the app](#see-what-the-app-is-made-of) whose boxes open with [everything known about them](#look-into-one-box), then the tables, jobs, schedules, durable runs, mailers and agent tools it declares | The app itself, CQL's schema, and the modules you require |
| Components | Mounts, unmounts, refreshes and events of live components | Live components, while monitoring is on |
| Mail, Mailbox, Storage, Features | Deliveries and previews, inbound mail, file operations, and feature flags with their switches ([what each shows](../../reference/dev/azu-dev.md#handlerdevdashboard)) | `azu/mail`, `azu/mailbox/cql`, `azu/storage` and `azu/features`, when the app loads them |
| Tracing | Latency distribution, slowest requests, endpoints by average time, profiler spans, memory trend | The monitor, the profiler and the memory monitor |
| Database | Query KPIs, recent queries (narrow them to slow, N+1 or failed), slow queries, patterns, N+1 analysis, transactions, connection pool. Browse: [the rows of each table and an SQL editor](#look-at-the-data) | An ORM integration: `require "azu/cql"` ([Database dashboard](../../reference/database-dashboard.md)) |
| CQL Runner | An editor for Crystal CQL that suggests your models, columns and scopes, checks what you write and runs it, rolled back unless you commit ([Tools](../../reference/dev/azu-dev.md#tools)) | An attached database and the `crystal` compiler |
| REST Client, Task Runner | Send a request to one of the app's routes, and run the app's tasks ([Tools](../../reference/dev/azu-dev.md#tools)) | The app itself |
| Jobs | The background jobs this process enqueued or ran, newest first: class, queue, state, the request behind each, duration and error. Narrow them to one state | A job integration: `require "azu/joobq"` ([JoobQ bridge](../../reference/api/joobq-bridge.md)), with or without the monitor |
| Cache | Hit rate, operation breakdown, recent operations | `Azu::Cache` operations, while monitoring is on |
| Config | The app's [secrets and settings](../../reference/dev/azu-dev.md#settings-and-flags), to change them in `.env.local`; server, templates, cache, performance, assets, uploads and i18n settings | The `.env` files and the app's configuration |

The button left of the filter, or the `[` key, collapses the sidebar into icons. Point at one for its name; counts that need
attention stay on it. The browser remembers the choice.

## See what the app is made of

The Catalog tab starts with a map: a box for each service, table, job, schedule, run and mailer, and for each cache,
host and model the app was seen using.

- A **solid** line is declared: a foreign key, or the job of a schedule.
- A **dashed** line is what this process did since it started: a service read a table, enqueued a job, sent a mail or
  called a host. It moves towards what is used. Call an endpoint and its lines appear at the next refresh, while everything
  else stays where it is. The text above the map says how many
  endpoints have been called; the others have no dashed line yet, which does not mean that they use nothing.

| To | Do |
| --- | --- |
| Move a box | Drag it, or use the arrow keys while it has the focus. The browser remembers the place; **Reset layout** forgets it |
| Move around | Drag the background, or click in the small map, which is there while a part is out of view |
| Zoom | The buttons, `+` and `-`, scroll with `Ctrl` or `Cmd` held, or two fingers. **Fit** shows everything again |
| Find a box | Type in the filter at the top of the page: the others fade. A service is found by the path or the handler of its endpoints too |

A service is the namespace of your endpoints: `Shop::Users::ShowEndpoint` belongs to `Users`.

### Look into one box

Click a box, or press `Enter` on it, and a drawer opens beside the map, which stays in use: click another box and the drawer
changes to it. It has, from the top:

| Part | Answers |
| --- | --- |
| Needs attention | What is wrong, worst first: failed and slow requests, N+1, slow statements, an endpoint without an access rule, a foreign key without an index. **Look** opens the evidence |
| Numbers | How often it ran, how often it failed, and p50, p95 and p99. With fewer than 20 calls only the slowest is shown |
| What a change reaches | What uses it, directly and through others: a service that enqueues the job that writes this table |
| What it uses | The same the other way. Each is a link to that box; the arrows at the top go back and forward |
| Its own details | For a service each endpoint with its numbers, access rule, fields, what it was seen using, **the file and line of its handler**, and a button for the REST client. For a table its columns, keys, models, and its statements with the lines that send them. For a job its queue, states and failures; for a mailer its previews; for a model its tokens; for a cache its hit rate |
| Recent requests and jobs | The newest, and then the slowest. Each opens its trace |

Set `AZU_EDITOR` (as for the [exception page](../errors/debug-exceptions.md)) and the lines of code open in your editor. **Copy as
Markdown** takes the report to a design document or an AI agent. `Esc`, or a click on the background, closes the drawer.

The numbers are of this process since it started, not of production, and of what the dashboard still keeps. A job that another
process runs is not counted.

### See how the tables are related

The Data part draws the declared tables as an entity-relationship diagram. A line goes from a foreign key to the column it
refers to: the forked end is many rows, a bar is one, and a circle means there may be none.

| To | Do |
| --- | --- |
| See what a table is joined to | Point at it, or go to it with `Tab` |
| Move a table | Drag it, or use the arrow keys while it has the focus. The browser remembers the place; **Reset layout** forgets it |
| Move around | Drag the background, or click in the small map |
| Zoom | The buttons, `+` and `-`, scroll with `Ctrl` or `Cmd` held, or two fingers. **Fit** shows everything again |
| Find a table or a column | Type in the filter at the top of the page: the other tables fade |
| See its rows | The magnifying glass in its corner opens it in the Database tab |

On a touch screen, zoom in first; then a finger moves the diagram instead of the page. **The tables as a list**, below the
diagram, has every column in plain tables.

### Read it from a script

For a script or an agent, the same is one JSON document, with the full schemas:

```bash
curl http://localhost:4000/dev-dashboard/catalog.json
```

## See what a request did

The Requests tab lists the newest requests and jobs. **Open** one for its waterfall, beside the list (or as a page of
its own, with `Ctrl` or `Cmd` held); logs, slow requests and queries link to it too. It has a row for each SQL statement,
transaction, cache and Redis operation, component step, mail, file operation, model call and request the app sent with `HTTP::Client`,
drawn where it ran. Click a row for the whole statement. A `SELECT` that ran several times with only its values
changing is marked **N+1**. The address keeps the filter: `/dev-dashboard#requests/5xx`. A job is listed under the request that enqueued it when it carries that request's id
([`Azu::Jobs::Traced`](../../reference/api/joobq-bridge.md)) and ran in this process.

The same as JSON, first the list and then one of them by its `id`:

```bash
curl http://localhost:4000/dev-dashboard/traces.json
curl http://localhost:4000/dev-dashboard/traces/12.json
```

To also keep headers and bodies, with the credentials in them replaced:

```crystal
require "azu"
require "azu/dev"

module MyApp
  include Azu

  configure do |config|
    config.traces.payloads = true # or AZU_TRACE_PAYLOADS=true
  end
end
```

Work in a fiber your code starts belongs to no request, unless the fiber takes the request along:

```crystal
require "azu"

if info = Azu::RequestContext.current?
  spawn do
    Azu::RequestContext.with(info.request_id, method: info.method, path: info.path) do
      # what runs here is in the request's trace
    end
  end
end
```

What is kept, and for how long: [Traces](../../reference/dev/azu-dev.md#traces).

## Look at the data

Open the **Database** tab and choose **Browse**. It needs a schema attached with
[`azu/cql`](../../reference/database-dashboard.md).

At the top is an SQL editor. It suggests names as you type, underlines what the database would refuse, and runs the
statement with `Ctrl Enter`. It only reads: a statement that writes is refused, and everything is rolled back. From the
**Activity** section, the terminal button beside a recorded query opens it there. [What each part does](../../reference/database-dashboard.md#sql-editor)
has the details.

Below it are the tables:

1. Choose a table. Sort by a heading, or filter by a column.
2. Click a foreign key to go to the row it names, or a "Referred to by" link for the rows that point here.
3. Columns that look like secrets say "Hidden". Click one to see it.

## Time your own code

In development the profiler is on from `start`. Wrap a block to see it under **Profiler spans** in the Tracing
tab:

```crystal
require "azu"
require "azu/dev"

report = Azu::DevelopmentTools.profile("build report") do
  (1..1000).sum
end
```

## Serve it at another path

```crystal
require "azu"
require "azu/dev"

dashboard = Azu::Handler::DevDashboard.new("/__dev") # its other paths move too, such as /__dev/sql
```

{% hint style="danger" %}
The dashboard has no login. It serves only in development, where Azu listens on `127.0.0.1` by default. If you bind
another address in development (`HOST=0.0.0.0`, as in a container), anyone who can reach the port sees your
requests, SQL and configuration.

Open it at `localhost`, a name under `.localhost` or an IP address. Any other name, such as `myapp.test` or a tunnel's
domain, gets `403`: a website could point its own name at your machine and read the dashboard through your browser.
{% endhint %}

## See also

- [Monitor performance in development](monitor-performance.md)
- [Dev tools](../../reference/dev/azu-dev.md)
- [Database dashboard](../../reference/database-dashboard.md)
- [Performance design](../../explanation/architecture/performance-design.md)
