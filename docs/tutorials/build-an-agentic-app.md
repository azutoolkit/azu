---
description: "Build an app that AI agents use safely: MCP tools behind an agent gate, a durable approval run with a model step and compensations, a live status page, property checks, model checks and a simulation."
---

# Build an agentic app

## What you'll build

You'll build expense approvals: an AI agent files an expense for the person it works for, and a model sorts it into a
category. A person with the `approver` role decides, and the money goes out once. The app is in
[`playground/agentic_app/`](https://github.com/azutoolkit/azu/tree/master/playground/agentic_app); this tutorial walks
through it file by file:

- three MCP tools, reachable only with an agent's token; filing and withdrawing need an agent that acts for a person;
- a durable run that asks the model once, waits for a person, pays, and undoes its work when a later step fails;
- a page that shows the expense's state live;
- specs that send the request contract's edge cases, check the run and the access rules without running them, and a
  simulation that finds a race between paying and withdrawing.

{% hint style="info" %}
Want an app to start from instead? The [Azu CLI](https://azutoolkit.org/docs/cli/getting-started/agentic-app) writes one: `azu new support --type agentic`
has sign-in, a page where people add their agents, the gate, a durable run and a person's approval. This tutorial explains
the parts.
{% endhint %}

## Prerequisites

- [Getting started](getting-started.md) and [Testing your app](testing-your-app.md)
- Crystal 1.22.1 or newer, and Redis (the durable run keeps its history there)
- From the repository root: `shards install`

## Step 1: The book

`book.cr` is the domain: the expenses and their states, in memory, behind one mutex. Every change goes through
`transition`, which runs under the lock and then calls `on_change`; Step 6 uses that hook for the live page.

<!-- skip -->
```crystal
def withdraw(id : Int64) : Bool
  transition(id) do |expense|
    next false unless expense.state.submitted? || expense.state.approved?
    expense.state = State::Withdrawn
    true
  end
end
```

The book also carries an [invariant](../reference/api/contracts.md): after `pay`, `refund` and `withdraw`, every
paid expense was sent to the payment provider, and nothing was sent that is not paid or being paid.

<!-- skip -->
```crystal
invariant(:pay, :refund, :withdraw) { paid_out_matches? }
```

## Step 2: Tools for agents

An agent calls the app through [MCP](../reference/api/mcp.md). An endpoint becomes a tool with `mcp_tool`, and its
request contract becomes the tool's input schema: the `validate` rules are the schema's `minimum`, `maxLength` and so
on, and each `@[Azu::Doc]` is a field's description.

<!-- skip -->
```crystal
struct SubmitRequest
  include Azu::Request

  @[Azu::Doc("The amount in cents: 1250 is 12.50")]
  getter amount_cents : Int64 = 0_i64
  @[Azu::Doc("What the money was spent on, as the receipt says")]
  getter description : String = ""

  validate amount_cents, gte: 1, lte: 500_000
  validate description, presence: true, size: 3..200
end

struct SubmitEndpoint
  include Azu::Endpoint(SubmitRequest, ExpenseView)

  post "/api/expenses"
  description "File an expense for the person you act for. A person with the approver role decides it."
  require_delegation "expenses:submit"
  mcp_tool "expenses_submit", title: "Submit an expense", idempotent: false

  def call : ExpenseView
    agent = principal!
    expense = Expenses.book.submit(Expenses.person(agent), agent.id, submit_request.amount_cents,
      submit_request.description)
    Azu::Runs.start("expense-approval", {id: expense.id}, principal: agent, id: expense.run_id)
    status 201
    ExpenseView.new(expense)
  end
end
```

`require_delegation` lets an agent in only when it acts for a person who gave it the `expenses:submit` scope. An
agent that acts for nobody gets `403`. The expense belongs to that person (`Expenses.person`: the agent's
`delegator`), and `visible!` answers 404 for an expense of someone else, unless an approver asks. `expenses_withdraw` is
built the same way. `expenses_get` changes nothing and has no `require_delegation`. See [Agents](../reference/api/agents.md).

The decision is not a tool. `humans_only!` keeps every agent out, delegated or not, and `require_role :approver`
keeps out the people who are not approvers:

<!-- skip -->
```crystal
struct DecideEndpoint
  include Azu::Endpoint(DecisionRequest, ExpenseView)

  post "/expenses/:id/decision"
  require_role :approver
  humans_only!
```

## Step 3: The gate

`server.cr` puts the handlers in front of the router. [`Handler::AgentGate`](../reference/api/agents.md) guards
`/mcp`, `/mcp/` (the MCP server answers at both) and `/api/`: a request there gets in only with the bearer token of an agent it knows. The gate looks agents up
by the SHA-256 digest of their token, so the app never stores a token itself. `Handler::Authentication` signs people
in with their bearer tokens, and keeps the principal the gate set.

<!-- skip -->
```crystal
gate = Azu::Handler::AgentGate.new(paths: ["/mcp", "/mcp/", "/api/"], prefix: "exp_") do |token, _context|
  agents[Azu::Auth::AgentToken.digest(token)]?
end
mcp = Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("expenses", "1.0.0"),
  instructions: "File expenses for the person you act for with expenses_submit ...")
[Azu::Handler::RequestId.new, Azu::Handler::Rescuer.new, gate, Azu::Handler::Authentication.new(app.config), mcp] of HTTP::Handler
```

The gate never looks at a cookie, so a browser signed in to the app cannot be made to act as an agent. A person's
token does not get past it either: `/mcp` answers `401` to anything but an agent's token.

## Step 4: The run

Submitting starts a durable [run](../reference/api/runs.md), one per expense (`id: expense.run_id`, so starting it
twice does nothing). The run survives a restart of the worker: its history is in Redis.

<!-- skip -->
```crystal
Azu::Runs.define "expense-approval", timeout: 7.days do
  step :classify, Classify, retry: retry_policy(attempts: 3, initial: 50.milliseconds), compensate: compensation(Unclassify)
  approval :review, by: Azu::Access.role("approver"), timeout: 2.days
  step :reimburse, Reimburse, input: input, compensate: compensation(Refund)
  step :record, Record, input: input
end
```

- `classify` asks the model for a category (Step 5).
- `approval :review` waits until a person decides, for at most two days. `Runs.approve` refuses an agent, and refuses
  a person who is not an approver (`by:`). A "no" fails the run.
- `reimburse` pays. If the agent withdrew the expense meanwhile, `Book#pay` refuses and the run stops.
- `record` books the payment in the ledger. If the ledger refuses, the run fails and the compensations run in
  reverse: `Refund` gives the money back, `Unclassify` clears the category.

The decision endpoint hands the person's answer to the run:

<!-- skip -->
```crystal
Azu::Runs.approve(expense.run_id, "review", principal: principal!, approve: decision_request.approve,
  note: decision_request.note.presence)
```

## Step 5: The model step

`Classify` calls the model through [`Azu::LLM.call`](../reference/api/llm.md). The block calls
any client the app has. Here it is `Expenses.model`, a stand-in that reads keywords, so the example runs without a
key. With `AI_API_KEY` set, `app.cr` drops the stand-in and the step asks a real model with
[`Azu::AI.ask(Sorted, prompt)`](../reference/api/ai.md), whose answer can only be one of the categories.

<!-- skip -->
```crystal
# without a key
category = Azu::LLM.call(model: "expenses-classifier", prompt: prompt) do |call|
  answer = Expenses.model.call(prompt)
  call.tokens(answer.tokens_in, answer.tokens_out)
  answer.category
end
```

Two things happen:

- **The call is counted.** An `Instrumentation::LLMEvent` records the model, the prompt's SHA-256, the tokens and
  the outcome. It never records the prompt's text, which here holds what the person spent money on. `azu dev` shows
  the calls in its telemetry, and the exception page shows those of a failing request.
- **The answer is kept.** Inside a step the call goes through `Runs.memo`: if the step fails after the model
  answered and is retried, the retry gets the same answer and does not pay for a second call.

## Step 6: The live page

`live.cr` holds a [Spark](../explanation/spark-live-views.md) component that shows one expense's state. The book's
`on_change` hook broadcasts each change on the expense's topic, and every open page re-renders:

<!-- skip -->
```crystal
def self.live! : Nil
  book.on_change = ->(expense : Expense) do
    Azu::PubSub.broadcast(topic(expense.id), ExpenseView.new(expense).to_json)
    nil
  end
end
```

The page signs which expense it shows into the component's session (`session: {"expense" => id}`), so a browser
cannot subscribe to another one.

## Step 7: A helper on your own page

Agents outside the app use its tools over MCP. `helper.cr` lets ada use the same tools in plain words, through
[`Azu::AI::Assistant`](../reference/api/ai.md#assistants):

<!-- skip -->
```crystal
Azu::AI::Assistant.new(for: principal, context: context, app: app, id: "helper",
  tools: ["expenses_submit", "expenses_get", "expenses_withdraw"],
  confirm: ["expenses_withdraw"], system: HELPER_SYSTEM)
```

The endpoints see an agent called `helper` that acts for ada, so `require_delegation "expenses:submit"` holds for it: ada has that
permission. It cannot approve anything, since `DecideEndpoint` is `humans_only!`. Withdrawing waits for ada's yes. The
conversation is kept on the server, and `POST /helper/decision` goes on with it.

## Step 8: Test it

`spec/playground/agentic_app_spec.cr` drives the app the way an agent and a person do, with the
[test client](../reference/api/testing.md) and a Redis namespace of its own. Three of its checks are worth
copying into any agentic app.

**The contract's edges.** [`Contract.check`](../reference/api/contracts.md) builds cases at the edges of the request's
`validate` rules: 0 and 1 cents, 500 000 and 500 001, a description of 2, 3, 200 and 201 characters, each field left
out. It sends them all and checks the answers. An accepted case must not fail with a 5xx, and a refused one must
answer 400 or 422.

<!-- skip -->
```crystal
report = Azu::Contract.check(agent_client, Expenses::SubmitRequest, "POST", "/api/expenses", seed: 11, count: 30)
report.ok?.should be_true, failure_message: report.to_s
```

**The model checks.** [`Verify.findings`](../reference/api/verify.md) reads the run's definition and every route's
access rules without running anything. It finds a wait with no timeout, a step with effects and no compensation
before a step that can fail, a write route open to agents without `require_delegation`, and an admin route without
MFA. Remove `require_delegation` from the withdraw tool and the spec fails with:

```text
warning access.agent_writes DELETE /api/expenses/:id: changes something, is open to agents and does not `require_delegation`: an agent can do it for no person
```

**The race.** `sim.cr` runs the payment and a withdrawal of the same expense at once, in 200 universes. A
[simulation](../reference/api/sim.md) decides from its seed which fiber runs at each scheduling point; here the
payment provider's call is one. The first version of `pay` checked the state, called the provider, and then wrote:

<!-- skip -->
```crystal
private def pay_racy(id : Int64) : Bool
  expense = find(id) || return false
  return false unless expense.state.approved?
  @payments.send(expense)
  transition(id) { |found| found.state = State::Paid; true }
end
```

```bash
crystal build -Dazu_sim playground/agentic_app/sim.cr -o bin/expenses_sim
EXPENSES_RACY=1 bin/expenses_sim --seeds 200
```

It finds a seed where the agent was told the withdrawal succeeded and the expense was paid anyway. `Book#pay` as it
is moves the state to `Paying` under the lock before it calls the provider, so a withdrawal during the call is
refused, and `bin/expenses_sim --seeds 200 --chaos` stays green. CI runs both.

## Step 9: Run it

```bash
crystal run playground/agentic_app/app.cr
```

It prints three tokens, once: the agent's, ada's (the person the agent works for) and bob's (an approver). Connect an
MCP client to `http://127.0.0.1:4000/mcp` with the agent's token, ask it to file an expense, then decide it as bob:

```bash
curl -X POST -H "Authorization: Bearer $BOB" -H "Content-Type: application/json" \
  -d '{"approve":true}' http://127.0.0.1:4000/expenses/1/decision
```

With `AI_API_KEY` set, ada can ask the helper:

```bash
curl -X POST -H "Authorization: Bearer $ADA" -H "Content-Type: application/json" \
  -d '{"text":"File my lunch, 12.50"}' http://127.0.0.1:4000/helper
```

`GET /expenses/1`, with ada's or bob's token, is the status page: it keeps the state live over Spark.

## Next steps

- [Agents](../reference/api/agents.md): delegated tokens, DPoP and `c.auth.agents = :opt_in`
- [MCP tools](../reference/api/mcp.md): tasks, so an agent can call a long tool and come back for the result
- [Runs](../reference/api/runs.md) and [LLM calls](../reference/api/llm.md)
- [Runtime contracts](../reference/api/contracts.md), [Verify](../reference/api/verify.md) and [Simulation](../reference/api/sim.md)
