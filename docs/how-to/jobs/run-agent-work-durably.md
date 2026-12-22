---
description: Run an agent's multi-step work so it survives restarts, retries its steps, and waits for a person before it does anything that cannot be undone.
---

# Run agent work durably

An agent's task is often several steps long: prepare a change, have a person look at it, then apply it. With
`azu/runs` each step is checkpointed in Redis. A worker that restarts picks the run up at the step it was on. The run
waits, for hours if need be, for a person's decision, and an agent can never give that decision itself.

## Prerequisites

- An Azu application with an endpoint that authenticates agents (see [Agents](../../reference/api/agents.md)).
- Redis, and the `joobq` shard at `~> 0.9` in `shard.yml`:

```yaml
dependencies:
  joobq:
    github: azutoolkit/joobq
    version: ~> 0.9
```

## Steps

{% stepper %}
{% step %}
#### Declare the run

Put the activities and the definition in a file that both the web process and the worker require:

<!-- prelude -->
```crystal
require "azu"
require "azu/runs"

struct RefundInput
  include JSON::Serializable
  getter order_id : Int64
  getter cents : Int64
end

class PrepareRefund
  def perform(input : RefundInput, context : JoobQPro::Workflows::ActivityContext) : String
    "refund #{input.cents} cents on order #{input.order_id}"
  end
end

class IssueRefund
  def perform(input : RefundInput, context : JoobQPro::Workflows::ActivityContext) : String
    # Runs.current.dedupe_key is the same on every attempt: pass it to the payment API as its idempotency key.
    "issued #{Azu::Runs.current.dedupe_key}"
  end
end
```

```crystal
Refund = Azu::Runs.define "refund", timeout: 2.days do
  step :prepare, PrepareRefund, retry: retry_policy(attempts: 3)
  approval :confirm, timeout: 1.day, by: Azu::Access.role("support")
  step :issue, IssueRefund, retry: retry_policy(attempts: 5)
end
```
{% endstep %}

{% step %}
#### Start it from the agent's request

In the endpoint the agent calls, start the run for the authenticated principal and answer with its id. Pass an id of
your own (here, from the order) so a repeated call starts nothing new:

<!-- skip -->
```crystal
id = Azu::Runs.start("refund", {order_id: order.id, cents: cents}, principal: current_user, id: "refund-#{order.id}")
```

The run is kept with the agent as its actor, and with the person the agent acts for as the delegator. Both can read
it with `Azu::Runs.status(id, principal: ...)`.
{% endstep %}

{% step %}
#### Run a worker

In the worker process, next to JoobQ's own `JoobQ.forge`:

<!-- skip -->
```crystal
worker = Azu::Runs.worker(activity_workers: 4)
worker.start
at_exit { worker.stop }
```
{% endstep %}

{% step %}
#### Let a person decide

Show waiting runs to the people who may decide them, for example `Azu::Runs.list(principal: current_user)` with
`config.visible` letting the support role see them. Decide from an endpoint that authenticated the person:

<!-- skip -->
```crystal
Azu::Runs.approve(id, "confirm", principal: current_user, approve: params.approve, note: params.note)
```

`Runs::Refused` says why a call was not allowed: the caller is an agent, it lacks the `support` role, or the step
has already been decided.
{% endstep %}
{% endstepper %}

## Offer it to agents as an MCP task

When the work is one endpoint, an agent can start it itself as an [MCP task](../../reference/api/mcp.md#tasks).
With `require "azu/mcp/tasks"` in both processes, `mcp_tool ..., task: true, confirm: true` makes each call a run
that waits for a person at the step `confirm`. The agent gets a `taskId` at once and polls `tasks/get`. Your page
decides with `Azu::Runs.approve(task_id, "confirm", principal: person)`, and the agent reads the endpoint's answer
with `tasks/result`. The worker runs the call as the agent: the route's access rules apply, from a snapshot of the
agent's roles and permissions, never its token.

## Verify

Start a run and stop the worker while the run waits on `confirm`. Start the worker again, approve, and
`Azu::Runs.wait(id, principal: ...)` answers `completed`, with `issue` run once. A declined decision leaves the run
`failed`, with the error "declined by <id>: <note>".

## See also

- [Runs reference](../../reference/api/runs.md)
- [MCP tasks](../../reference/api/mcp.md#tasks)
- [Run background jobs](background-jobs.md)
