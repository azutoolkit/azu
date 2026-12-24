---
description: Let a model use your app's own endpoints for the signed-in person, within limits, and ask the person before a call that cannot be taken back.
---

# Let a model use your app

A person writes "file my lunch, 12.50", and the app does it. `Azu::AI::Assistant` gives a model some of your endpoints as
tools and runs the calls it asks for. The endpoints keep their request contracts and access rules.

You need `require "azu/ai/assistant"` and a key, see [AI](../../reference/api/ai.md#configuration).

## Offer the endpoints

A tool is an endpoint with [`mcp_tool`](../../reference/api/mcp.md), the same one agents outside your app can use:

<!-- prelude -->
```crystal
require "azu"
require "azu/ai/assistant"

struct NoteRequest
  include Azu::Request

  @[Azu::Doc("What to write down")]
  getter text : String

  validate text, presence: true, size: 1..500
end

struct NoteView
  include Azu::Response

  def initialize(@text : String)
  end

  def render
    {text: @text}.to_json
  end
end

struct WriteNoteEndpoint
  include Azu::Endpoint(NoteRequest, NoteView)

  post "/api/notes"
  mcp_tool "notes_write", title: "Write a note", description: "Writes down one note for the person."

  def call : NoteView
    content_type "application/json"
    NoteView.new(note_request.text) # save it for the person here
  end
end
```

Turn on [authentication](../middleware/authenticate-and-authorize.md) (`config.auth`), with a rule on the route or a default such as
`config.auth.default_access = Azu::Access.authenticated`. Access rules are not checked without it.

## Ask

```crystal
struct HelpRequest
  include Azu::Request

  getter text : String

  validate text, presence: true, size: 1..2000
end

struct HelpView
  include Azu::Response

  def initialize(@turn : Azu::AI::Assistant::Turn)
  end

  def render
    {
      text:     @turn.text,
      done:     @turn.calls.map { |call| {tool: call.title, ok: call.ok?} },
      question: @turn.question,
      pending:  @turn.pending.map { |call| {tool: call.title, arguments: call.arguments} },
    }.to_json
  end
end

struct HelpEndpoint
  include Azu::Endpoint(HelpRequest, HelpView)

  post "/helper"
  humans_only!

  def call : HelpView
    content_type "application/json"
    helper = Azu::AI::Assistant.new(for: principal!, context: context, tools: ["notes_write"],
      system: "You write down notes. Answer in one sentence.")
    HelpView.new(helper.ask(help_request.text))
  end
end
```

The model may call `notes_write` and nothing else. The endpoint sees an [agent](../../reference/api/agents.md) that acts
for the person, with the person's roles and permissions: `principal!.id` is `assistant` and `delegator` is the person. Use
the delegator for "whose note is this". Endpoints marked `humans_only!` cannot be tools.

{% hint style="warning" %}
A question can cost several model calls. Let only signed-in people ask, limit how often with
[`Azu::Handler::Throttle`](../../reference/handlers/built-in.md#handlerthrottle), and set the
[limits](../../reference/api/ai.md#limits) of one question.
{% endhint %}

## Ask the person first

What the model reads can talk it into a call: a note, an e-mail or a file may hold instructions. Let the person confirm what moves
money, deletes or sends something out, with `mcp_tool "...", confirm: true` or here:

<!-- skip -->
```crystal
helper = Azu::AI::Assistant.new(for: principal!, context: context, tools: ["notes_write", "notes_send"],
  confirm: ["notes_send"])
turn = helper.ask("Send my notes to Bo")
if turn.waiting?
  save_for(principal!.id, helper.to_json) # on the server
end
```

Show `turn.pending`, each with its exact arguments, and two buttons that send `turn.question` back. The endpoint behind them
goes on where the conversation stopped:

<!-- skip -->
```crystal
helper = Azu::AI::Assistant.from_json(saved_for(principal!.id), for: principal!, context: context)
turn = helper.decide(decision_request.question, approve: decision_request.approve)
save_for(principal!.id, helper.to_json)
```

- Never send `to_json` to the browser: whoever can change it decides what is called.
- Save it after every turn, and after an error too: tools that ran by then did run.
- With several servers give decisions a shared store, so that a yes counts once:
  `config.ai.decisions = Azu::Cache::RedisStore.new`.

## Show what happens

A question can take a minute. The block gets each call before it runs:

<!-- skip -->
```crystal
turn = helper.ask(question) { |call| show("#{call.title} ...") }
```

## Test it

```crystal
require "azu/ai/testing"

model = Azu::AI.fake do |request|
  request.messages.last.results.empty? ? Azu::AI.use("notes_write", {text: "Milk"}) : "Written down."
end
```

The fake asks for the tool, your real endpoint runs, and `model.requests.last.messages.last.results` holds what the model was told.

## See also

- [AI: assistants](../../reference/api/ai.md#assistants)
- [Build an agentic app](../../tutorials/build-an-agentic-app.md), which has such a helper
- [MCP tools](../../reference/api/mcp.md) and [Agents](../../reference/api/agents.md)
