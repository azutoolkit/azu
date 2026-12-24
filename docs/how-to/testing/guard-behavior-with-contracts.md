---
description: Write down what a service or endpoint promises, have every call check it, and see in review when a promise changes.
---

# Guard behavior with contracts

A spec checks the cases someone wrote down. A contract checks every call, in development, in the specs and in
production, and its text is pinned so that weakening it is a visible change.

These are runtime contracts, `Azu::Contract`: promises about your own methods. What an endpoint accepts and returns is
its request and response: see [Requests, responses and contracts](../../explanation/concepts/contracts.md).

{% stepper %}
{% step %}
#### Load contracts

<!-- prelude -->
```crystal
require "azu"
require "azu/contract"
```
{% endstep %}

{% step %}
#### State what the method expects and ensures

```crystal
class Wallet
  include Azu::Contract

  getter cents : Int64

  expects(:pay) { amount > 0 && amount <= cents }
  ensures(:pay, old: cents) { |left, before| left == before - amount }
  invariant { cents >= 0 }

  def initialize(@cents : Int64)
  end

  def pay(amount : Int64) : Int64
    @cents -= amount
  end
end
```

`expects` reads the arguments by name. `ensures` gets the result and the value of `old:`, taken before the call.
`invariant` runs after every method that has a contract.
{% endstep %}

{% step %}
#### Put the endpoint's promise on `call`

```crystal
struct RefundRequest
  include Azu::Request

  getter cents : Int64 = 0

  validate cents, gt: 0
end

struct RefundResponse
  include Azu::Response

  def initialize(@cents : Int64)
  end

  def render
    {refunded: @cents}.to_json
  end
end

struct RefundEndpoint
  include Azu::Endpoint(RefundRequest, RefundResponse)
  include Azu::Contract

  post "/refunds"

  expects(:call) { refund_request.cents <= 50_000 }

  def call : RefundResponse
    RefundResponse.new refund_request.cents
  end
end
```

The request contract refuses bad input with a 422. The `expects` states what the code relies on; when it does not
hold, the request answers 500 and the log names the contract and the values it saw.
{% endstep %}

{% step %}
#### Choose what production does

Contracts are checked everywhere by default. To log a broken contract in production instead of failing the
request, set `AZU_CONTRACTS=log`, or give one contract its own mode:

```crystal
class Report
  include Azu::Contract

  ensures(:rows, mode: :log) { |rows| rows.size <= 10_000 }

  def rows : Array(String)
    [] of String
  end
end
```
{% endstep %}

{% step %}
#### Pin the promises

Write the entries to a file and commit it:

```crystal
File.write("azu.contracts.lock", Azu::Contract::Lock.to_json)
```

Each line is one contract, one `validate` rule or the OpenAPI document, with the SHA-256 of its text. When a change
loosens a rule, the diff of that file shows the line that changed.
{% endstep %}
{% endstepper %}

## How many specs to write

Fewer than without contracts, but not none. A contract checks only the calls that happen, so specs still have to make
those calls before production does. The specs exercise the code, and the contracts do much of the asserting.

To decide where a rule goes: when it is true for every call, make it a contract. When it is true for one example, make
it a spec.

### Specs a contract replaces

- **Validation edges.** One [`Contract.check`](../../reference/api/contracts.md#property-cases-azucontractproperties-and-azucontractcheck)
  per endpoint that takes a JSON body sends cases at the edges of its `validate` rules. It does not generate from a
  `match:` pattern: write those cases by hand.
- **An assertion repeated in many specs.** State "the balance is never negative" once as an `invariant`, and every spec
  that calls a method with a contract checks it.
- **A relation between input and result.** "The new balance is the old one minus the amount" is an `ensures`.

### Specs you still need

- **The right answer for a known input.** For an accepted case, `Contract.check` fails only on a 5xx: a wrong total
  with a 200 passes, unless an `ensures` covers it.
- **Side effects:** the row was saved, the mail was sent, the job was queued.
- **Access rules:** who gets a 401 or a 403.
- **Refusals a user can cause.** Handle an overdraft in the code and answer a 4xx. A broken contract is a 500: it means
  a bug in the program.
- **Fixed bugs:** one regression spec each.
- **Flows over several requests, and races.** For races, [simulate the app](simulate-your-app.md).

### A starting point

These numbers are a rule of thumb, not a target:

| Code | Contracts | Specs |
|---|---|---|
| Simple CRUD endpoint | Its `validate` rules only | One success, one per access rule, one `Contract.check` |
| Service with business rules | One to three, on the methods that matter | One per distinct outcome, usually two to five |
| Money, stock, permissions, state changes | `expects`, `ensures` and an `invariant` | The same, plus edge cases and concurrency |
| Getters, formatting, glue | None | None, or covered by an endpoint's spec |

Do not write a spec that only repeats a contract, or an `ensures` that copies the method's body: both repeat the same
mistake.

## See also

- [Runtime contracts](../../reference/api/contracts.md)
- [Validate requests](../validation/validate-requests.md)
- [Test endpoints](test-endpoints.md)
