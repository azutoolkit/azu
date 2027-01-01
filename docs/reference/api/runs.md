---
description: "Azu::Runs: durable work of several steps on JoobQ workflows, with the principal that started it, a person's approval, and who may see it."
---

# Runs

`require "azu/runs"` gives an application durable runs. A run is work of several steps that survives restarts,
retries a step that failed, and can wait for a person's decision. It is a [JoobQ](https://github.com/azutoolkit/joobq)
workflow (JoobQ 0.9 and later, `require "joobq/pro"`), with its history kept in Redis, so any worker process picks
it up where it stopped. azu adds four things on top:

- **The actor:** who started the run, kept on the run.
- **The `approval` step:** a wait for a person's decision.
- **The step's context:** `Runs.current`.
- **The rules:** who may read, cancel and decide a run.

It is opt-in, and `require "azu"` alone does not load it. It needs the `joobq` shard (`~> 0.9`) in the application's
`shard.yml` and a Redis server. JoobQ reads that server from `REDIS_URL` or `REDIS_HOST`/`REDIS_PORT`.

<!-- prelude -->
```crystal
require "azu"
require "azu/runs"

struct BuildInput
  include JSON::Serializable
  getter sha : String
end

class BuildActivity
  def perform(input : BuildInput, context : JoobQPro::Workflows::ActivityContext) : String
    "image-#{input.sha}"
  end
end

class ReleaseActivity
  def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : String
    "released for #{Azu::Runs.current.actor.try(&.id)}"
  end
end
```

```crystal
Deploy = Azu::Runs.define "deploy", timeout: 1.day do
  step :build, BuildActivity, retry: retry_policy(attempts: 3)
  approval :ship, timeout: 4.hours, by: Azu::Access.role("deployer")
  step :release, ReleaseActivity, input: {image: output(:build), approved_by: output(:ship, :by)}
end
```

## Declaring a run

`Azu::Runs.define(name, version = 1, timeout = nil) { ... }` takes JoobQ's workflow DSL and returns its blueprint:
- `step` runs an activity;
- `wait_for`, `timer` and `child` wait for a signal, for a time, or for a child workflow;
- `parallel` and `sequence` group steps;
- `query`, `retry_policy` and `compensation` declare queries, retries and compensations;
- `input(...)` and `output(...)` pass values between steps.

The [workflow DSL reference](https://github.com/azutoolkit/joobq/blob/master/docs/reference/workflow-dsl.md) lists them.
Declare each run once, at load time, in a file that both the web process and the worker require.

An activity is a class with `perform(input : T, context : JoobQPro::Workflows::ActivityContext)` that returns
something JSON can carry. It must be safe to run twice: delivery is at least once. Use `Runs.current.dedupe_key` to
make an outside effect happen once.

### `approval`

`approval(id, timeout: nil, by: nil, after: [] of String, only_if: nil)` waits for a person's decision, sent with
`Runs.approve`.
- **Output:** the step's output is the `Azu::Runs::Decision`: `approve`, `by` (the approver's id), `note` and `at`
  (Unix ms). Later steps read it with `output(:ship, :by)`.
- **Decline and timeout:** a no ends the run as failed, with "declined by <id>: <note>". No answer within `timeout`
  ends it as failed too, and the step is `failed`.
- **Who decides:** `by:` is an `Access::Requirement` the approver must satisfy. Without it, any person may decide.
  An agent never may, whatever `by:` says.
- **The added step:** azu adds a step named `<id>-decision` after it, which ends the run on a no. It shows in the
  run's steps.

## Starting and controlling runs

| Call | Answers |
| --- | --- |
| `Runs.start(name, input, principal:, id: nil)` | The run's id. The actor is taken from `principal` (an agent's delegator included). Starting an id that exists does nothing, so pass your own id to make a start idempotent |
| `Runs.start(name, input, actor:, id: nil)` | The same, for work the application starts itself: `actor: Azu::Runs::Actor.new("system")` |
| `Runs.approve(id, step, principal:, approve: true, note: nil)` | The `Decision` sent. Raises `Runs::Refused` for an agent, for a principal `by:` does not accept, for a step that is not waiting or not an approval, and for a finished run; `Runs::NotFound` when there is no run |
| `Runs.status(id, principal:)` | `Runs::Status`, or nil when the run does not exist or `principal` may not see it |
| `Runs.list(principal:, status: nil, limit: 50, scan: 500)` | The runs `principal` may see, newest first, among the `scan` most recent |
| `Runs.cancel(id, principal:, reason: nil)` | False when the run had finished. Steps not started never run; completed steps with a `compensate:` are undone. Raises `Runs::NotFound` when there is no run `principal` may see |
| `Runs.wait(id, principal:, timeout: 30.seconds)` | The status once the run has finished, or when `timeout` passes. Raises `Runs::NotFound` like `cancel` |
| `Runs.output(id, principal:)` | The run's output once it completed: each step's output by step id |
| `Runs.worker(**options)` | A `JoobQPro::Workflows::Worker` that runs every declared run; `start` it in the worker process and `stop` it before exit |

```crystal
person = Azu::Auth::Identity.new("ada")
reviewer = Azu::Auth::Identity.new("bob", roles: ["deployer"])
id = Azu::Runs.start("deploy", {sha: "4f2c9e1"}, principal: person)
# ... later, when bob has looked at the build:
Azu::Runs.approve(id, "ship", principal: reviewer, note: "staging is green")
Azu::Runs.wait(id, principal: person).status # => "completed"
```

### Who may see a run

A principal sees a run when it started it, or when it is the person the agent that started it acts for. Anyone else
sees it only when `Runs.config.visible` returns true for it, for example an operator role. This covers `status`,
`list`, `output` and `cancel`. Deciding an approval is asked of the step's `by:` instead: a reviewer is usually not
the one who started the run.

## The actor and the step's context

`Runs::Actor` is who started the run, as it was then. It has:
- `id`;
- `agent?`;
- `delegator`, the person an agent acts for;
- `request_id`, the request that started the run.

It is stored on the run as the search attributes `azu_actor`, `azu_agent`, `azu_delegator` and `azu_request`, written
with the start in one step. It holds identifiers only, never a token.

Inside an activity, `Azu::Runs.current` is the step's `Runs::Context`:
- `run_id`, `step`, `attempt` and `actor`;
- `request_id`;
- `heartbeat` for a step declared with `heartbeat:`;
- `cancel_requested?`;
- `dedupe_key`.

Each attempt runs in an `Azu::RequestContext` with the run's request id, so SQL through `azu/cql` and log lines are
tagged with the request that started the run. Each attempt is also recorded in `Azu::JobStore` under the queue
`runs`, with the class `<run>/<step>`.

## Who a step acts as

A step that acts for its caller in a worker that never saw the request (an [MCP task](mcp.md#tasks) calling its
tool) needs the caller's principal, and the token that proved it is not stored. `Runs::Snapshot.of(principal)`
records what the principal could do (id, name, roles, permissions and scopes, MFA, `amr`, `acr`, and for an agent
its delegator, supervisor, client and chain) without its claims or any credential, and `Snapshot#principal`
rebuilds an `Auth::Identity` or `Auth::Agent` from it.

`Runs.principal_for(actor, snapshot)` is what such a step calls. By default it rebuilds the snapshot's principal.
Set `config.principal` to load the caller again instead: for your own principal class, or to stop the work of an
agent revoked since the call (return nil, and the step fails without a retry).

```crystal
Azu::Runs.configure do |config|
  config.principal = ->(actor : Azu::Runs::Actor, snapshot : Azu::Runs::Snapshot) {
    actor.id == "revoked-agent" ? nil : snapshot.principal.as(Azu::Auth::Principal?)
  }
end
```

## Memoized answers: `Runs.memo`

Inside a step, `Runs.memo(key) { ... }` runs the block on the first attempt and stores its answer as JSON. The answer
is kept in the runs store, under the run, the step and `key`. A retried attempt gets the stored answer back and does
not run the block. Use it around a call that costs money or must not happen twice, such as a model call or a
charge. [`Azu::LLM.call`](llm.md) uses it.

<!-- skip -->
```crystal
class Summarize
  def perform(input : Ticket, context : JoobQPro::Workflows::ActivityContext) : String
    summary = Azu::Runs.memo("summary") { model.summarize(input.body) }
    post(summary) # if this raises, the retry posts the same summary without asking the model again
    summary
  end
end
```

- Outside a step the block just runs, every time.
- The answer's type must round-trip through JSON.
- An exception is not stored: the next attempt runs the block again.
- Two calls with the same key in one step share one answer.
- The answers of a run are one Redis hash (`Runs.memo_key(run_id)`). It expires `config.memo_ttl` (30 days) after
  the last write. A run deleted by retention keeps its hash until then.

## Configuration

```crystal
Azu::Runs.configure do |config|
  # Before every step: false stops the run (non-retryable). For an agent whose token was revoked since.
  config.actor_check = ->(actor : Azu::Runs::Actor) { actor.id != "revoked-agent" }
  # Lets an operator read, list and cancel runs it did not start.
  config.visible = ->(principal : Azu::Auth::Principal, actor : Azu::Runs::Actor?) { principal.has_role?("ops") }
  # The principal a step that acts for its caller runs as (see above); nil (the default) rebuilds the snapshot.
  config.principal = nil
  # How long a run's memoized answers are kept after the last one (`Runs.memo`).
  config.memo_ttl = 30.days
end
```

`Runs.store=` replaces the workflow store, for a namespace of the application's own:
`JoobQPro::Workflows::Store.new(redis, namespace: "acme")`.

## `Runs::Status`

`Status` is a value that is safe to show to the run's actor. It carries no input or output values, only names,
states and errors:

| Field | Value |
| --- | --- |
| `id`, `name` | The run and its definition |
| `status` | `pending`, `running`, `completed`, `failed`, `terminated`, `cancelled`, `timed_out`, `continued_as_new` |
| `actor` | The `Actor`, or nil for a run azu/runs did not start |
| `steps` | `id`, `state` (`pending`, `scheduled`, `running`, `waiting`, `retry_wait`, `completed`, `failed`, `skipped`, `cancelled`), `attempts`, `error` |
| `waiting` | The `approval` step the run waits on (`step`, `since`), or nil |
| `error` | Why the run failed |

## Seen in azu dev

When the app loads `azu/runs`, `Instrumentation.runs` returns the 50 newest runs, whoever started them, as
`Instrumentation::RunRow` values: `id`, `name`, `status`, `actor` (the actor's id), `agent`, `waiting` (the
approval step it waits on), `error` and `started_at` (unix milliseconds). Like `Status`, a row carries no input or
output. With `azu/dev` the telemetry `azu dev` reads has a `runs` section (`total`, `waiting`, `failed` and the
rows), and `features.runs` reads `enabled`, or `unavailable` when the app does not load `azu/runs`. A Redis that
cannot be reached gives no rows; the dashboard keeps running. The feed only reads: approving and cancelling stay
with `Runs.approve` and `Runs.cancel`.

## What it does not do

- **The simulator:** it does not run runs. JoobQ's workflow store is Redis with Lua scripts, which `azu/sim` does
  not model. Test runs against a Redis of the test's own, in a namespace of its own.
- **Approver identity:** an approval does not prove who the approver is. `Runs.approve` trusts the principal it is
  given, so call it from an endpoint that authenticated that person.
