---
description: "Azu::LLM.call: account for each model call by the prompt's digest, tokens, time and outcome, and replay its answer when a run's step is retried."
---

# LLM calls

`Azu::LLM.call` wraps the code that asks a model. [`Azu::AI`](ai.md) uses it for every request; use it yourself around a
model client of your own. Each call is reported as one `Instrumentation::LLMEvent`, with:
- the model;
- the SHA-256 of the prompt;
- the tokens in and out;
- the time it took;
- how it ended.

The prompt's text and the answer are never recorded. Inside a step of a durable run ([Runs](runs.md)), the answer is
kept with `Runs.memo`, so a retried step gets the same answer without paying for the call again.

<!-- skip -->
```crystal
summary = Azu::LLM.call(model: "claude-sonnet-5-6", prompt: prompt) do |call|
  reply = anthropic.messages(model: call.model, prompt: prompt)
  call.tokens(reply.usage.input_tokens, reply.usage.output_tokens)
  reply.text
end
```

`Azu::LLM` is part of core (`require "azu"`). Without subscribers, a call costs one SHA-256 of the prompt and a nil
check.

## API

| Method | Returns | Notes |
| --- | --- | --- |
| `LLM.call(model : String, prompt, key : String? = nil, &block : Call -> T)` | `T` | Runs the block and reports the call. Inside a run's step, T must round-trip through JSON |
| `LLM.digest(prompt)` | `String` | The hex SHA-256 of a string prompt, or of the JSON of anything else (a list of messages) |

The block gets a `Call`:

| Method | Notes |
| --- | --- |
| `#model`, `#prompt_sha256` | What the call is for |
| `#tokens(input, output)` | The tokens the model counted. Leave it out when the client does not say |

`key` names the call for `Runs.memo`. The default is `llm:<model>:<digest>`, so the same prompt in the same step is
asked once. Give a key of your own to ask the same prompt twice on purpose, for example to sample.

## `Instrumentation::LLMEvent`

| Field | Value |
| --- | --- |
| `model`, `prompt_sha256` | The model and the prompt's digest |
| `tokens_in`, `tokens_out` | `Int64?`: what the block reported (a replayed call reports what the first attempt did) |
| `duration` | `Time::Span` |
| `outcome` | `ok`, `error`, `replayed` when a retried step got the stored answer, or `stopped` when the caller ended the call: it left the block with `break` or `return`, or set `call.stopped = true` and raised |
| `error` | The exception's class name. Not its message, which may quote the prompt |
| `request_id`, `run_id`, `step` | Where the call was made |

Listen with `Azu::Instrumentation.on_llm(enabled) { |event| ... }`. An exception the block raises is reported, then
raised again.

## Seen in azu dev

With `azu/dev`, development keeps the newest 200 calls (`Dev::LLMStore`). The telemetry `azu dev` reads has an `llm`
section:
- `calls`, `replayed` and `errors`;
- `tokens_in` and `tokens_out`, counting calls with outcome `ok` or `stopped` (a replayed call cost nothing);
- the newest calls as `recent`.

`features.llm` reads `enabled` once a call was made. The exception page of a failing request has a **Model calls**
panel with the calls that request made, by digest.

## What it does not do

- **Calling the model:** retries, rate limits and streaming stay with the client in the block.
- **Price:** it counts tokens and does not turn them into money.
- **Replay outside a run:** outside a step, every call asks the model.

## See also

- [AI](ai.md): the client Azu ships
- [Runs](runs.md)
- [Runtime contracts](contracts.md)
- [Build an agentic app](../../tutorials/build-an-agentic-app.md): a model step in a durable run, end to end
