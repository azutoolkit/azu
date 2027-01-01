---
description: "Azu::AI: ask Claude, OpenAI, Gemini, Grok or a model server of your own, get typed answers checked by a request contract, let the model use your endpoints, and fake the model in specs."
---

# AI

`require "azu/ai"` lets an app ask a model. An answer is text, or an `Azu::Request` that passed its `validate` rules. It
is opt-in (`require "azu"` alone does not load it) and needs no extra shard.

```crystal
require "azu"
require "azu/ai"

struct Triage
  include Azu::Request

  @[Azu::Doc("1 is cosmetic, 4 is an outage")]
  getter severity : Int32
  getter summary : String

  validate severity, gte: 1, lte: 4
  validate summary, presence: true, size: 1..280
end

ticket = "Checkout has failed for everyone since 9:00."

answer = Azu::AI.ask("Summarise this ticket: #{ticket}", system: "Two sentences, no greeting.")
answer.text

triage = Azu::AI.ask(Triage, ticket, system: "You sort support tickets.")
triage.severity # => 3
```

What a model writes is untrusted input, a typed answer included: its shape and rules were checked, not whether it is
true. The prompt is sent to the provider, so do not put into it what must not leave your systems.

## Configuration

`config.ai`, or the environment:

| Variable | Property | Meaning |
| --- | --- | --- |
| `AI_PROVIDER` | `provider` | `anthropic` (default), `openai`, `gemini`, `grok` or `custom` |
| `AI_API_KEY` | `api_key` | The provider's key. `custom` may do without one |
| `AI_MODEL` | `model` | The model. Claude's default is `claude-opus-5-6`; every other provider must be told |
| `AI_URL` | `url` | For `custom` only: the base address of a server that speaks Chat Completions, such as `http://localhost:11434/v1` for Ollama. `http://` is accepted only for a server on the same machine |

| Property | Default | Meaning |
| --- | --- | --- |
| `effort` | not set | How hard the model thinks: `low`, `medium`, `high`, ... Not set, Claude gets `medium` and others their own default. A model that knows no such setting refuses it |
| `max_tokens` | `16_000` | The most a model may write, its thinking included |
| `fallback` | `true` | When Claude declines, another Claude model is asked inside the same call. `Answer#model` names the one that wrote the answer. Only the Fable 5.1 and 5.2, Opus 5, 5.5 and 5.6 and Sonnet 5.5 and 5.6 models have one: any other raises `Declined` |
| `retries` | `2` | How often a request is sent again when the provider is busy or cannot be reached |
| `max_wait` | 30 seconds | The longest wait between two attempts. A provider that asks for more ends the call |
| `deadline` | 5 minutes | For one request with its retries and waits. In a stream: the longest silence |
| `connect_timeout` | 10 seconds | |
| `stream_deadline` | 30 minutes | For one [streamed](#streaming) answer with its retries and waits |

In a strict environment (production, staging) an app that requires `azu/ai` does not boot without a key, a model and a
valid address, or a `config.ai.client` of its own. The key does not show in `inspect` or in an error.

`claude-opus-5-6` needs 30-day data retention at Anthropic. An organization with zero data retention sets another model,
such as `claude-opus-5-5`.

## API

| Method | Returns | Notes |
| --- | --- | --- |
| `AI.ask(prompt, system: nil, model: nil, effort: nil, max_tokens: nil, key: nil)` | `Answer` | `prompt` is a `String`, or an `Array(AI::Message)` that ends with the user |
| `AI.ask(T, prompt, ...)` | `T` | `T` is an `Azu::Request`. The same options |
| `AI::Message.user(text)`, `.assistant(text)` | `Message` | One turn of a conversation |

An `Answer` has `text`, `model`, `tokens_in` and `tokens_out`. `tokens_in` includes tokens the provider read from or wrote to its
cache.

## Streaming

`AI.stream` takes the options of `ask` and gives the block each piece of the text as the model writes it. It returns the
whole `Answer`.

<!-- skip -->
```crystal
answer = Azu::AI.stream("Explain this invoice: #{invoice}") { |text| print text }
```

| Method | Returns | For |
| --- | --- | --- |
| `AI.stream(prompt, ..., handle: AI::Handle.new) { \|text\| }` | `Answer` | Any code |
| `AI.events(prompt, ..., heartbeat: 5.seconds)` | `Azu::Response::EventStream` | An endpoint, read by the browser's `EventSource` |
| `AI.stream(socket, prompt, ...)` | `Azu::Spark::Task` | A Spark component, which gets `AI::Progress` in `handle_info` |

[Stream a model's answer](../../how-to/real-time/stream-a-model-answer.md) shows the last two in a page.

- **Stopping:** leave the block with `break`, or call `stop` on an `AI::Handle` given as `handle:` from another fiber.
  The connection to the provider is closed at once, also while the model is still thinking (one that is only being opened,
  after `connect_timeout` at the latest), and `AI.stream` raises `Stopped`
  when a handle stopped it. `events` stops when the reader is gone, which it notices at the next piece or
  heartbeat; a component's answer stops when the component is gone or asks something else.
- **Errors can come after text.** A request is sent again only until the first piece was given. After `Declined`, throw away
  what was shown.
- **Time:** `deadline` is the longest silence in a stream, `stream_deadline` the longest answer.
- **Accounting:** a stopped call is reported with the outcome `stopped` and the tokens known by then. The provider usually
  tells the tokens of the answer at its end, so that count can be too low. When Claude declined and another model went
  on, the count is that of the model which finished.
- **In a run's step** a finished answer is kept, and a retry gets it in one piece. A stopped one is not kept.
- **Typed answers are not streamed:** half a JSON document cannot be checked. Use `ask`.

`AI::Progress` has `text` (everything so far), `state` (`writing?`, `done?`, `failed?`) and, when it failed, a `reason` and a
`message` for the page. The reasons are `declined`, `cut_off`, `busy` and `failed`; `events` also has `interrupted`. The page is
never told what the provider said; the log has it.

## Typed answers

The contract's JSON Schema is sent as the format of the answer. The answer is then read and checked with
[`Azu::Structured`](structured.md). When it breaks a rule, it is sent back once with what was wrong; when the second answer
is wrong too, `Azu::Structured::Invalid` is raised with the problems.

Providers accept only a part of JSON Schema, so the schema is changed before it is sent:

- Ranges, lengths and patterns become words in the field's description. They are still checked on the answer.
- A field that is nilable or has a default may be `null`, which reads as `nil` or as the default.
- `Azu::AI::UnsupportedSchema` is raised for a field an answer cannot be held to: a `Hash`, a `JSON::Any`, a type
  that contains itself. Use a list of small structs in place of a `Hash`.

`@[Azu::Doc("...")]` on a field tells the model what belongs there.

## Assistants

`require "azu/ai/assistant"` (it loads `azu/ai` and `azu/mcp`) lets a model use the app's own
[`mcp_tool`](mcp.md) endpoints for a person. [Let a model use your app](../../how-to/real-time/let-a-model-use-your-app.md) shows it
in a page.

<!-- skip -->
```crystal
helper = Azu::AI::Assistant.new(for: principal!, context: context, tools: ["expenses_submit", "expenses_get"])
turn = helper.ask("File my lunch, 12.50")
turn.text
```

| Method | Returns | Notes |
| --- | --- | --- |
| `Assistant.new(for:, tools:, system: nil, confirm: [], context: nil, app: App.default, id: "assistant", model: nil, effort: nil, max_tokens: nil, limits: nil, key: nil)` | `Assistant` | Begins a conversation. `context` is the request, which the person's sign-in is checked with before each call. `id` is how the endpoints see the agent |
| `Assistant.from_json(json, for:, context: nil, app: App.default, id: "assistant", limits: nil, key: nil)` | `Assistant` | Goes on with one, for the same person and provider |
| `#ask(question) { \|call\| }` | `Turn` | The block, which may be left out, gets each call before it runs |
| `#decide(question, approve:) { \|call\| }` | `Turn` | The person's answer to the calls that wait. `question` is `Turn#question` |
| `#resume { \|call\| }` | `Turn` | Goes on after a limit or an error, with the limits counted anew |
| `#calls` | `Array(Call)` | The calls since the last question, also after an error |
| `#to_json` | `String` | The conversation. Keep it on the server |

A `Turn` is `finished?`, `waiting?` or `limited?`. It has the `text`, the `calls`, the `pending` calls and their `question`, the
`limit` that was reached, `tokens_in` and `tokens_out`. A `Call` has the `tool`, its `title`, the `arguments`, the `outcome` (`Open`,
`Ok`, `Failed`, `Declined`, `Dropped`) and the `result`.

- **Who calls.** The endpoints see an `Auth::Agent` with the person as its `delegator` and the person's roles and permissions (those that are also in
  its scopes, where the person's token has fewer). It passes `require_delegation` for scopes the person has. It never counts as verified by a second factor, and `humans_only!` routes are no
  tools. The person must be a person: not an agent, and not one who is still enrolling.
- **Access rules need `config.auth`**, as for any request.
- **Which tools.** Only those named. A name the model makes up, and arguments that break the contract, go back to it as an error it
  can correct. `new` raises `ArgumentError` for a name the app has no tool for, and for a `task: :required` tool.
- **Waiting for a person.** A tool with `confirm: true`, or named in `confirm:`, does not run before `decide`. The other calls of the
  same turn run first. A decision counts once, for the calls that were shown, for `limits.decision_time`. All calls that wait are
  decided together. A new question while one waits is a no.
- **What runs.** Calls run one after another, and only when the model stopped to use tools: a declined or cut-off answer runs nothing.
- **The conversation** goes back to the model as it was, its thinking included. It continues with the provider, the model, the instructions
  and the tools it began with; a tool removed from the app since answers an error.
- **Untrusted text.** What tools return can steer the model. Name few tools, and confirm what cannot be taken back.
- **Log.** Each call is logged by the tool's name and its outcome, without arguments or results. When an endpoint raises, the path of
  the call is logged with the error, as for any MCP call.
- **In a run's step** finished model calls, tool calls and decisions are kept, so a retry does not repeat them; a call that
  failed is kept as failed, and the model was told. A tool that was cut off halfway may run again: use tools there that can be
  repeated. Several assistants in one step are told apart by the order they are made in. When that order can change on a retry
  (fibers), give each a `key:`.

### Limits

`config.ai.limits`, or `limits:` for one assistant, is an `Azu::AI::Assistant::Limits`:

| Limit | Default | For one question |
| --- | --- | --- |
| `steps` | 10 | Requests to the model |
| `calls` | 50 | Tool calls |
| `tokens` | 200,000 | Tokens in and out. The conversation counts again at every step, as the provider bills it |
| `time` | 10 minutes | |
| `result_size` | 50,000 | The characters of one tool's result the model is given. It is told of a cut |
| `decision_time` | 1 day | How long a person has to decide |

A limit is looked at between two steps, so the last step can go over it. `config.ai.decisions` is the cache store that counts
decisions, by default in this process only: with several servers set an `Azu::Cache::RedisStore`. In a strict environment the app
logs a warning at start while it is not set.

## Errors

All inherit from `Azu::AI::Error`. No message holds the key. The message of `Unusable` may hold a sentence of the
provider's (200 characters at most), which may quote the request.

| Error | When |
| --- | --- |
| `Declined` | The model declined to answer |
| `CutOff` | The answer reached `max_tokens` or filled the model's context |
| `Unavailable` | The provider is busy, over its limit, failing or out of reach, also after the retries. `retry_after` is what it asked for |
| `Rejected` | The provider did not accept the key, or the key may not do what was asked |
| `Unusable` | The provider refused the request (an unknown model, for example) or answered something that cannot be read |
| `SchemaFailed` | An `Unusable`: twice, the model could not write an answer of the asked shape |
| `Refused` | An [assistant](#assistants) does not go on: another person's conversation, a decision that came too late or twice, a sign-in that ended |
| `Stopped` | A streamed answer was stopped with its handle |
| `UnsupportedSchema` | See [Typed answers](#typed-answers) |
| `NotConfigured` | A key, a model or an address is missing or wrong |

A prompt that cannot be sent raises `ArgumentError` instead: a message without text, a conversation that does not end with the
user, or a `max_tokens` that is not positive.

## Accounting and runs

Every request goes through [`Azu::LLM.call`](llm.md): the model, the tokens and the time are reported, with a digest of the
question and never its text. The correction of a typed answer is a second call and counted as one.

In a step of a [durable run](runs.md) the answer is kept, so a retried step does not pay for it again. The same question
asked twice in one step is asked once; give a `key:` to ask it again on purpose. A key stands for the question: use
each one for one question and one contract only. A typed answer that was wrong twice is not kept, so the retried step
asks for its correction again. Answers are stored in Redis for `Runs.config.memo_ttl`.

## In specs

While specs run (`CRYSTAL_ENV` is `test` or `pipeline`) nothing is asked unless a fake is installed: the call raises
`NotConfigured`.

<!-- skip -->
```crystal
require "azu/ai/testing"

it "sorts a ticket" do
  model = Azu::AI.fake { |request| %({"severity": 3, "summary": "Card refused"}) }

  Triager.new.sort("My card is refused").severity.should eq 3
  model.requests.first.prompt.should contain "card"
ensure
  Azu::AI.unfake
end
```

`AI.stream`, `AI.events` and a component get the fake's text word by word. Work of a component runs in a fiber of its own, so
give it a moment: `view.trigger("ask", question: "Hi").settle(50.milliseconds)`.

The block gives the text of the answer, an `AI::Answer`, or an `AI::Reply` with the reason the model stopped. It may raise:
`raise Azu::AI::Unavailable.new("busy")`. `Azu::AI.use("notes_write", {text: "Milk"})` is a reply that asks for a tool;
`.and_use(tool, arguments)` on it asks for another in the same turn. The fake answers for every app of the process. To ask a
real model from a spec, call `Azu::AI.unfake` and set `config.ai.client = Azu::AI::Http.new(config.ai)`.

## What it does not do

- **Images, files and embeddings.** Prompt caching is used by assistants only.
- **A limit on spending across questions:** an assistant stops at a number of tokens for one question.
- **In an assistant:** text while it is written, tools in parallel, tools that are not endpoints, tools of other MCP servers,
  shortening a long conversation.

## See also

- [LLM calls](llm.md), for a client of your own
- [Structured input](structured.md)
- [Runs](runs.md)
