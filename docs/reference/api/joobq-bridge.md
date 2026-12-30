---
description: "Carry the request id into JoobQ jobs, enqueue only after a successful response, and see a request's jobs on the exception page."
---

# JoobQ bridge

`require "azu/joobq"` connects [JoobQ](https://github.com/azutoolkit/joobq) background jobs to Azu. It is opt-in:
`require "azu"` alone does not load JoobQ, and the `joobq` shard is a dependency of your application, not of Azu.
The bridge needs JoobQ 0.8 or newer.

```yaml
# shard.yml
dependencies:
  joobq:
    github: azutoolkit/joobq
    version: ~> 0.8
```

The bridge is the module `Azu::Jobs`. It is not called `Azu::JoobQ` so that `JoobQ` keeps meaning the shard inside an
application that includes `Azu`.

```crystal
require "azu"
require "azu/joobq"

struct WelcomeMailJob
  include JoobQ::Job
  include Azu::Jobs::Traced

  getter user_id : Int64

  def initialize(@user_id : Int64)
    @queue = "mail"
  end

  def perform
    Log.info { "welcome mail for #{user_id}, request #{Azu::RequestContext.current_id}" }
  end
end

JoobQ.configure do
  queue "mail", 4, WelcomeMailJob
end
Azu::Jobs.install # after JoobQ.configure, before JoobQ.forge
```

| Part | What it does |
| ---- | ------------ |
| `Azu::Jobs.install` | Adds `Azu::Jobs::Middleware` to JoobQ's pipeline and subscribes `Azu::Jobs::Events` to JoobQ's events. Calling it again changes nothing |
| `Azu::Jobs::Traced` | A job that includes it carries the id of the request that built it |
| `Azu::Jobs::Middleware` | Runs every job inside an `Azu::RequestContext` and records the run |
| `Azu::Jobs.enqueue_later(job, in: nil)` | Holds the job until the response is a success; `in: 5.minutes` runs it that much later |
| `Azu::Jobs::Handler` | The handler that holds and releases those jobs |
| `Azu::JobStore` | The recent jobs of this process, read by the exception page, the dev dashboard and `azu dev` |

## The request id in a job

A job that includes `Azu::Jobs::Traced` has a `request_id` property. Its value is the id of the request being served
when the job object is built, and nil outside a request. It is stored with the job, because JoobQ has no metadata
field of its own, so a job enqueued by one process keeps it when another process runs it.

`Azu::Jobs::Middleware` runs each job inside `Azu::RequestContext.with`:

| Field of the context | Value |
| -------------------- | ----- |
| `request_id` | The job's `request_id`; `job_<job id>` for a job without one |
| `method` | `JOB` |
| `path` | The queue name |
| `endpoint` | The job class |

So `Azu::RequestContext.current_id` inside `perform` is the id of the request that enqueued the job, and the SQL the
job runs through [`azu/cql`](cql-bridge.md) is tagged with it. A worker process must call `Azu::Jobs.install` too.

`install` adds the middleware last, after JoobQ's own: a job that raises is recorded as failed and the exception then
reaches JoobQ's retry middleware unchanged. A middleware you add after `install` runs inside it. A new JoobQ
configuration (`JoobQ.set_config`, `JoobQ.reset_config`) needs a new `install`.

A stored job without a request id reads back without one, whichever request reads it.

{% hint style="warning" %}
JoobQ before 0.8.3 sets up `Log` from the environment when it is required (`Log.setup_from_env`, level `info`
unless `LOG_LEVEL` says otherwise). From 0.8.3 it does so only when `LOG_LEVEL` is set. In both cases, put
`require "azu/joobq"` before the code that configures your logging, or your backends and level are replaced.
{% endhint %}

## Enqueue after the request succeeds

A job enqueued in the middle of an endpoint runs even when the endpoint fails afterwards, and it can run before the
request's database transaction has committed. `Azu::Jobs.enqueue_later` avoids both:

```crystal
require "azu"
require "azu/joobq"

struct ReceiptJob
  include JoobQ::Job
  include Azu::Jobs::Traced

  getter order_id : Int64

  def initialize(@order_id : Int64)
  end

  def perform
  end
end

struct CreateOrder
  include Azu::Endpoint(Azu::Request, Azu::Response::Empty)

  post "/orders"

  def call : Azu::Response::Empty
    Azu::Jobs.enqueue_later(ReceiptJob.new(42_i64)) # held; enqueued when the answer is below 400
    status 201
    Azu::Response::Empty.new
  end
end

handlers = [
  Azu::Handler::Rescuer.new,
  Azu::Jobs::Handler.new, # outside Azu::CQL::Middleware, so after its commit
] of HTTP::Handler
```

| Outcome of the request | Held jobs |
| ---------------------- | --------- |
| Status below 400 | Enqueued, in the order they were held |
| Status 400 or above | Dropped |
| The request raises | Dropped |

`enqueue_later` returns true when the job was held. It returns false and enqueues at once when there is nothing to
hold it: outside a request, or when `Azu::Jobs::Handler` is not in the handler chain.

With `in:` the job goes to JoobQ's delayed jobs instead of its queue, and becomes due that long after the call. The delay
is added to the job's expiry, so a job never expires while it waits.

The jobs are enqueued after the endpoint has returned. If the queue cannot be reached at that moment the response is
not changed: the failure is logged as an error (`azu.jobs`) and the remaining jobs are still tried. Use
`SomeJob.enqueue` inside the endpoint when a job that cannot be enqueued must fail the request.

A streamed response (`Azu::Response::Stream`, server-sent events) writes its body inside the handler chain, so held
jobs wait until the stream ends, and are dropped when it ends by raising. Enqueue directly in an endpoint that streams.
A WebSocket channel's callbacks run outside the chain: `enqueue_later` there enqueues at once.

## What the process remembers

`Azu::JobStore.instance` keeps the last 500 jobs this process enqueued or ran: id, queue, class, state (`enqueued`,
`running`, `completed`, `failed`, `retrying`, `dead`), the request id, the duration and the error of the last attempt.
The error is the exception's class and message, cut at 500 characters, with the values of the job's
`encrypted_property` fields replaced as JoobQ does in its own records. It is filled by:

- every `SomeJob.enqueue(...)` and `JoobQ.enqueue(job)`, with the id of the request that called it (traced or not);
- `Azu::Jobs::Middleware`, for runs in this process;
- `Azu::Jobs::Events`, for what JoobQ decides after a failure (`retrying`, `dead`) and for jobs enqueued in a batch.

It is read by:

- the development exception page: a **Jobs** panel lists the jobs the failing request had already enqueued, since
  they will run although the request failed;
- the dev dashboard: a **Jobs** tab lists the last 100, newest first, and counts the failed and dead ones next to
  its name ([Use the dev dashboard](../../how-to/performance/use-dev-dashboard.md));
- `Azu::Dev::Telemetry`, whose snapshot has a `jobs` field (`counts` by state, the 30 most recent) when the store is
  not empty.

The store is per process. A job that a separate worker process runs stays `enqueued` in the web process's store.
JoobQ's own API and UI remain the place to manage queues.

## Limits

- `SomeJob.delay` and `SomeJob.batch_enqueue` do not pass through `JoobQ.enqueue`: such a job still carries its
  `request_id` when it is `Traced`, but the store does not know which request enqueued it.
- `enqueue_later` holds jobs in memory: a process that dies between the response and the enqueue loses them. It is
  not a transactional outbox.
- JoobQ uses its own Redis connection pool, configured through JoobQ (`REDIS_URL`, `REDIS_HOST`); it does not share
  `Azu::Redis`.
