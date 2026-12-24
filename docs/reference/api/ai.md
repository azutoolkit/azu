---
description: "Azu::AI: ask Claude, OpenAI, Gemini, Grok or a model server of your own, get typed answers checked by a request contract, and fake the model in specs."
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
| `fallback` | `true` | When Claude declines, another Claude model is asked inside the same call. `Answer#model` names the one that wrote the answer |
| `retries` | `2` | How often a request is sent again when the provider is busy or cannot be reached |
| `max_wait` | 30 seconds | The longest wait between two attempts. A provider that asks for more ends the call |
| `deadline` | 5 minutes | For one request with its retries and waits. It is checked between attempts and as the answer arrives, so a server that trickles its answer can take up to about twice as long |
| `connect_timeout` | 10 seconds | |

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

An `Answer` has `text`, `model`, `tokens_in` and `tokens_out`.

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
| `UnsupportedSchema` | See [Typed answers](#typed-answers) |
| `NotConfigured` | A key, a model or an address is missing or wrong |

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

The block gives the text of the answer, an `AI::Answer`, or an `AI::Reply` with the reason the model stopped. It may raise:
`raise Azu::AI::Unavailable.new("busy")`. To ask a real model from a spec, set
`config.ai.client = Azu::AI::Http.new(config.ai)`.

## What it does not do

- **Streaming, tools and agents:** an answer comes as a whole, and the model cannot call anything.
- **Images, files, prompt caching and embeddings.**
- **A limit on spending:** it counts tokens and does not stop at a sum.

## See also

- [LLM calls](llm.md), for a client of your own
- [Structured input](structured.md)
- [Runs](runs.md)
