---
description: "Azu::Contract: state what a method expects and ensures, check it on every call, and pin the text of every promise in a lockfile."
---

# Runtime contracts

{% hint style="info" %}
This page is about `Azu::Contract`, for the methods you write. For what an endpoint accepts and returns, see
[Requests, responses and contracts](../../explanation/concepts/contracts.md).
{% endhint %}

`require "azu/contract"` lets a type state what its methods promise: `expects` before a call, `ensures` after it,
and `invariant` after every call that has a contract. A broken promise raises `Azu::Contract::Violation`, a 500
problem that names the contract. `Azu::Contract::Lock` lists every contract, every request `validate` rule and the
OpenAPI document with the SHA-256 of its text, so a change to what the code promises shows up as a change to one
file. It is opt-in (`require "azu"` alone does not load it). It does not prove anything about a method body: a
contract is checked when the method runs, with the values it runs with.

<!-- prelude -->
```crystal
require "azu"
require "azu/contract"

class Account
  include Azu::Contract

  getter balance : Int32

  expects(:withdraw) { amount > 0 }
  ensures(:withdraw, old: balance) { |result, before| result == before - amount }
  invariant { balance >= 0 }

  def initialize(@balance : Int32 = 10)
  end

  def withdraw(amount : Int32) : Int32
    @balance -= amount
  end
end
```

```crystal
account = Account.new
account.withdraw(3) # => 7
account.withdraw(-1) # raises Azu::Contract::Violation: Account#withdraw expects amount > 0 did not hold
```

## Compile time and run time

The macros run when the program is compiled; the conditions are checked when it runs.

- **Compile time.** `expects`, `ensures` and `invariant` record their blocks. When the type is complete, each method
  they name is defined again around the original, with the checks written in. The compiler type-checks the blocks like
  any other code and refuses a malformed contract (see [Behavior](#behavior)). It does not check that a condition
  holds: `account.withdraw(-1)` compiles.
- **Run time.** Every call to the method evaluates the conditions, as the [mode](#options) says.

For the `Account` above, `withdraw` becomes roughly this:

<!-- skip -->
```crystal
def withdraw(amount : Int32) : Int32
  raise Violation unless amount > 0                # expects
  before = balance                                 # old:
  result = previous_def                            # the method you wrote
  raise Violation unless result == before - amount # ensures
  raise Violation unless balance >= 0              # invariant
  result
end
```

## API

### Declaring contracts

These are macros, called in the body of a type that includes `Azu::Contract`. Each names an instance method of
that type; every overload of the method gets the contract.

| Macro | Block | Notes |
|---|---|---|
| `expects(method, mode = nil, &)` | no parameters; reads the method's arguments by name and the instance | Checked before the method runs |
| `ensures(method, old = nil, mode = nil, &)` | `\|result\|` or `\|result, old\|` | Checked after the method returned. `old:` is an expression evaluated before the call; the block's second parameter is its value |
| `invariant(*methods, mode = nil, &)` | no parameters | Checked after each of `methods`, or after every method that has an `expects` or `ensures` when none is named |

On an endpoint, the method is `call`: `expects(:call) { create_post_request.title.size < 80 }`. The endpoint's
`requires` is a different thing: it declares [access rules](auth.md).

### `Azu::Contract`

| Method | Returns | Notes |
|---|---|---|
| `Azu::Contract.mode` | `Mode` | The mode of contracts that name none, in a strict environment. `AZU_CONTRACTS` unless set in code, else `Check` |
| `Azu::Contract.mode=(mode : Mode?)` | `Mode?` | Sets it; `nil` goes back to `AZU_CONTRACTS` |
| `Azu::Contract.effective(declared : Mode?)` | `Mode` | The mode a contract runs with: `Check` outside the strict environments, else its own `mode:` or `mode` |

`Azu::Contract::Mode` is `Check`, `Log` or `Off`.

### `Azu::Contract::Violation`

A `Response::Error`.

| Method | Returns | Notes |
|---|---|---|
| `#contract` | `String` | The contract that did not hold: `Account#withdraw expects amount > 0` |
| `#counterexample` | `Hash(String, String)` | The arguments, the instance variables (`@balance`), `result` and `old`, each as `inspect`, without secrets |
| `#status` | `HTTP::Status` | `INTERNAL_SERVER_ERROR` |
| `#code` | `String` | `"contract_violated"` |

### `Azu::Contract::Lock`

| Method | Returns | Notes |
|---|---|---|
| `Lock.entries(app = App.default)` | `Array(Entry)` | Every contract, every `validate` rule and the OpenAPI document of `app`, sorted by symbol |
| `Lock.to_json(app = App.default)` | `String` | `{"v": 1, "entries": [...]}`, one entry per line |
| `Lock.contracts` | `Array(Entry)` | The contracts only |
| `Lock.validations` | `Array(Entry)` | The `validate` rules only, one entry per field of every `Azu::Request`. A subclass has entries for the rules it declares itself |

An `Entry` has `symbol`, `kind`, `text` and `sha256`:

| `kind` | `symbol` | `text` |
|---|---|---|
| `expects`, `ensures` | `Account#withdraw expects[0]`, numbered per method in declaration order | The block, plus ` (old: balance)` for an `ensures` with a snapshot |
| `invariant` | `Account invariant[0]` | The block, plus ` on deposit, withdraw` when it names methods |
| `validate` | `CreatePostRequest.title` | The options: `{presence: true, size: 3..80}`. Those of several calls for the field are sorted and joined with `, ` |
| `openapi` | `openapi` | The [OpenAPI document](openapi.md) of the app, without `info` |

### Property cases: `Azu::Contract.properties` and `Azu::Contract.check`

`Azu::Contract.properties(T, seed:, count:)` reads the `validate` rules of the request contract `T` from its JSON
Schema ([Structured input](structured.md)) and builds cases at their edges. For a string, that is the `size` bounds
and one past each. For a number, its bounds and one past. For an `in:` rule, every member and one stranger. Each
field is also left out once. Random fills from the seed come last. Each case is labelled by `Structured.parse`, so
the label is what the contract says, never a guess. The same seed gives the same cases.

| Method | Returns | Notes |
|---|---|---|
| `Contract.properties(type, seed = Random.new_seed, count = 100)` | `Array(Properties::Case)` | Up to `count` distinct cases: the typical case first, then one per edge value, then random fills |
| `Contract.check(client, type, method, path, *, seed, count = 100, headers = nil)` | `CheckReport` | `require "azu/contract/check"` (loads `azu/testing`): sends every case as a JSON body through the [test client](testing.md) |

A `Case` has `params` (`Hash(String, JSON::Any)`), `valid?`, `problems` (one line per refused rule) and `json`.

`Contract.check` judges each answer:
- an accepted case must not answer 5xx (an exception or `contract_violated`);
- a refused case must answer 400 or 422, because the endpoint's code never sees it.

A `CheckReport` has `ok?`, `seed`, `cases` and `failures`. Each `Failure` holds `sent`, `status`, `reason`, `shrunk`
and `body`. `shrunk` is the smallest case that still fails the same way: each field goes back to the typical
case's value, or is left out, while the endpoint still answers wrongly. `to_s` prints the seed and the shrunk cases:

<!-- skip -->
```crystal
require "azu/contract/check"

it "answers what SignUpRequest says" do
  report = Azu::Contract.check(Azu::Testing::Client.new(app), SignUpRequest, "POST", "/sign_up", seed: 42)
  report.ok?.should be_true, failure_message: report.to_s
  # 1 of 40 cases failed (seed 42):
  #   the contract accepts this case and the endpoint answered an error (500): {"name":"ab","age":100,"role":"admin"}
end
```

A `match:` pattern is not generated from: a case that breaks it is labelled invalid. A boolean is sent as
both values, an array empty and with one item. Fields of other types keep their one sample value.

## Options

| Option | Type | Default | Environment variable |
|---|---|---|---|
| `Azu::Contract.mode` | `Mode` | `Check` | `AZU_CONTRACTS` (`check`, `log`, `off`) |
| `mode:` on a contract | `:check`, `:log`, `:off` | `Azu::Contract.mode` | — |

## Behavior

- A call runs, in order: the method's `expects`, the `old:` snapshots, the method, its `ensures`, then the
  invariants that apply to it.
- Outside the strict environments (development and test) every contract is checked, whatever the mode. In a strict
  environment (`Azu.strict_environment?`: production and staging by default) a contract runs with its own `mode:`,
  else `Azu::Contract.mode`:
  - `Check` raises `Violation`;
  - `Log` writes a warning on `azu.contract` and lets the call go on;
  - `Off` does not evaluate the block. The `old:` snapshot is still taken.
- A violation is logged on `azu.contract` with its counterexample:
  `Account#withdraw expects amount > 0 did not hold (amount=-1, @balance=10)`.
- The counterexample leaves out what lets somebody in:
  - what has a name that looks like a secret (`token`, `password`, `cookie`, ...) is shown as `[FILTERED]`, also as a
    field of a request contract or inside another object, a hash or a string;
  - the HTTP request is shown as its method and path (`[value]` for a part that could be somebody's), without headers,
    query or body, and headers and cookies by their names only;
  - a `Bearer` token, an `Authorization` or `Cookie` header, a `password=...` pair and the password of an address are
    taken out of any text.
- A value is cut at 4,000 characters; a list that may hold requests or objects shows its first 20 entries.
- A secret in a field whose name does not say so (`@value`, `@note`) is still logged. Give such a type an `inspect` that
  leaves it out.
- A violation raised in an endpoint answers `500` through the app's error format. The counterexample is the
  error's `details` in development only, which the [envelope format](../errors/error-types.md) prints; otherwise the body
  names the contract and nothing else:

  ```json
  {"type":"about:blank","title":"Contract violated","status":500,"detail":"TransferEndpoint#call expects transfer_request.amount < 100 did not hold","errors":[],"error_id":"88e18cbec7b2870252a4fd5c5704ce77","instance":"/transfer"}
  ```

- A contract's text is the compiler's rendering of its block with each run of whitespace made one space. Changing
  the spacing or the line breaks of a block does not change its hash; adding or removing parentheses does.
- The compiler refuses:
  - a contract on a method the type does not define as an instance method;
  - an `expects` block with parameters;
  - an `ensures` block with more than two parameters, or with two and no `old:`;
  - a `mode:` other than `:check`, `:log` and `:off`;
  - an `invariant` that names no method on a type with no other contract;
  - a method with a contract that takes a block through `yield`: name the block parameter (`&block`).

## Limits

- A violation undoes nothing. `ensures` and `invariant` are checked after the method ran, so what it changed stays
  changed: `Account.new(10).withdraw(20)` raises, and the balance is -10. Do not go on using an object after rescuing
  its violation, state what must be refused up front as an `expects`, and put database writes in a transaction that
  the exception rolls back.
- `Off` is not entirely free. The mode is read at run time, so the wrapper stays in the program and still evaluates
  `old:` on each call. The arguments are not inspected when every contract of the method is off.
- A contract that is checked or logged calls `inspect` on every argument on each call, before the method runs, so that
  the counterexample shows what the method was given. Mind this on a method that is called very often or takes large
  arguments.
- Only instance methods. A class method (`def self.run`) cannot have a contract.
- A subclass does not inherit its parent's contracts as wrappers: the parent's methods are wrapped, a method the
  subclass redefines is not.
- A change of whitespace inside a string literal in a contract's block does not change its hash.
- Generic types are left out of `Lock.entries`.

## See also

- [Guard behavior with contracts](../../how-to/testing/guard-behavior-with-contracts.md)
- [How many specs to write with contracts](../../how-to/testing/guard-behavior-with-contracts.md#how-many-specs-to-write)
- [Request](request.md)
- [OpenAPI](openapi.md)
