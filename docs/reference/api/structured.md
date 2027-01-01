---
description: "Azu::Structured: read a model's JSON output (or any JSON from outside) into a request contract and check it with the contract's validate rules."
---

# Structured input

`Azu::Structured` reads JSON that does not come from a request into an [`Azu::Request`](request.md) contract,
and checks it with the contract's `validate` rules. Use it for a language model's structured output, a webhook
payload or a tool's result. It is part of core (`require "azu"`). It parses and validates; it does not call a
model.

<!-- prelude -->
```crystal
require "azu"

struct Triage
  include Azu::Request

  getter severity : Int32
  getter summary : String

  validate severity, gte: 1, lte: 4
  validate summary, presence: true

  def initialize(@severity = 1, @summary = "")
  end
end

result = Azu::Structured.parse(Triage, %({"severity": 9, "summary": "Disk full"}))
result.ok?                    # => false
result.problems.map(&.field)  # => ["severity"]
```

## API

### `Azu::Structured`

| Signature | Returns | Notes |
|---|---|---|
| `parse(type, json : String)` | `Structured::Result(T)` | `type` includes `Azu::Request` |
| `schema(type)` | `String` | The contract's JSON Schema (2020-12) as JSON, self-contained (`$defs`) |
| `schema_map(type)` | `OpenAPI::Map` | The same schema as a map, to embed in a larger document |

### `Azu::Structured::Result(T)`

| Signature | Returns | Notes |
|---|---|---|
| `value` | `T?` | `nil` unless the input parsed and passed every rule |
| `value!` | `T` | Raises `Structured::Invalid`, whose message lists the problems |
| `ok?` | `Bool` | The input parsed and passed every rule |
| `problems` | `Array(Structured::Problem)` | `Problem#field` (empty for the whole document) and `Problem#message` |

## Behavior

- **Rules.** The same `validate` rules a request is checked with, so a value that passes is one an endpoint
  would accept.
- **Problems.** A broken rule gives the field's name and the rule's message. A missing or mistyped field gives
  that field with the parser's message. A document that is not JSON gives one problem with an empty field,
  and so does a `Time` or `UUID` that cannot be read.
  `problems` is JSON-serializable, so it can go back to the model as the reason to try again.
- **Schema.** `schema` is built like the [OpenAPI](openapi.md) request schema: the rules become keywords
  (`minimum`, `maxLength`, `pattern`, `enum`), and fields without a default are `required`.

## Limits

- Rules whose arguments are computed, and custom validators, are checked by `parse` but do not appear in
  `schema`.

## See also

- [Request](request.md)
- [MCP tools](mcp.md)
- [Validate requests](../../how-to/validation/validate-requests.md)
