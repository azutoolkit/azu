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

Without the variable there is no monitor: the dashboard still serves, but Overview, Logs and Performance Tracing
show no requests.
{% endstep %}

{% step %}
#### Open it

Send a few requests to your app, then open <http://127.0.0.1:4000/dev-dashboard>.
{% endstep %}
{% endstepper %}

![The development dashboard overview](../../assets/dev-dashboard/overview-light-desktop.png)

The page refreshes itself every 15 seconds, and skips a refresh while you are busy with it: a log entry or the
command palette open, focus inside a panel, text selected, or the browser tab hidden. **Live** pauses and resumes
the refresh. Press `/` to filter the current tab, `Ctrl K` (`Cmd K` on macOS) to search routes, logs and tabs, and
the trash button to clear the recorded numbers.

## What each tab shows

| Tab | Shows | Filled by |
| --- | --- | --- |
| Overview | What needs attention, uptime, memory, latency, routes, traffic, errors, cache, database, components and runtime | All of the below |
| Logs | Requests, cache operations and component events, newest first; each opens into a request and response inspector | The monitor; cache and component events while monitoring is on |
| Errors | Every server error since boot, grouped by class and the line that raised it; each opens its exception page ([Debug exceptions](../errors/debug-exceptions.md)) | `Rescuer`, in development, with or without the monitor |
| Routes | The handler pipeline given to `start`, drawn as a [Mermaid](https://mermaid.js.org) flowchart (the request going down through each handler to the router and the endpoint, the response coming back up, with a note on what each of Azu's handlers does; Mermaid is served by the dashboard itself, and without JavaScript the same chain shows as a plain list), and every registered route | The app itself |
| Components | Mount, refresh and event timings of live components | Live components, while monitoring is on |
| Performance Tracing | [Traces](#see-what-a-request-did): what each request and job did, as a waterfall. Latency distribution, slowest requests, endpoints by average time, profiler spans, memory trend | The monitor, the profiler and the memory monitor |
| Database | Query KPIs, slow queries, patterns, N+1 analysis, transactions, connection pool, SQL playground | An ORM integration: `require "azu/cql"` ([Database dashboard](../../reference/database-dashboard.md)) |
| Jobs | The background jobs this process enqueued or ran, newest first: class, queue, state, the request behind each, duration and error | A job integration: `require "azu/joobq"` ([JoobQ bridge](../../reference/api/joobq-bridge.md)), with or without the monitor |
| Cache | Hit rate, operation breakdown, recent operations | `Azu::Cache` operations, while monitoring is on |
| Config | Server, templates, cache, performance, assets, uploads and i18n settings | The app's configuration |

## See what a request did

Performance Tracing lists the newest requests and jobs. **Open** one for its waterfall: a row for each SQL statement,
transaction, cache and Redis operation, component step, mail, model call and request the app sent with `HTTP::Client`,
drawn where it ran. Click a row for the whole statement. A `SELECT` that ran several times with only its values
changing is marked **N+1**. A job is listed under the request that enqueued it when it carries that request's id
([`Azu::Jobs::Traced`](../../reference/api/joobq-bridge.md)) and ran in this process.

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

## Time your own code

In development the profiler is on from `start`. Wrap a block to see it under **Profiler spans** in Performance
Tracing:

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

dashboard = Azu::Handler::DevDashboard.new("/__dev") # the SQL playground moves to /__dev/sql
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
