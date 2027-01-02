---
description: "Azu::Features: feature flags with per-scope switches and percentage rollouts, decided by the environment, a memory or Redis store, and the definition."
---

# Feature flags

`require "azu/features"` adds feature flags. It is opt-in (`require "azu"` alone does not load it) and needs no
extra shard. A flag is defined in code, then switched at runtime for everyone, for one scope (a user, an
account) or for a share of the scopes. Its only web interface is the dev dashboard.

```crystal
require "azu"
require "azu/features"

Azu::Features.define :new_checkout, description: "The one-page checkout"

Azu::Features.active?(:new_checkout)          # => false
Azu::Features.enable(:new_checkout, for: 42)
Azu::Features.active?(:new_checkout, for: 42) # => true
```

## API

### `Azu::Features`

| Signature | Returns | Notes |
|---|---|---|
| `define(name, default: false, percentage: nil, description: nil)` | `Features::Definition` | `name` is lower case letters, digits and underscores, starting with a letter, 63 characters at most |
| `active?(name, for: nil)` | `Bool` | raises `UnknownFeature` for a name that was not defined |
| `enable(name, for: nil)` | `Nil` | for everyone, or for one scope. For everyone, it replaces a `rollout` |
| `disable(name, for: nil)` | `Nil` | |
| `rollout(name, percentage)` | `Nil` | on for that share of the scopes, 0 to 100. Replaces a switch for everyone; switches for single scopes stay |
| `reset(name)` | `Nil` | forgets every runtime switch of the flag |
| `definitions` | `Array(Features::Definition)` | |
| `with(name, enabled = true) { }` | the block's value | forces the flag inside the block; for specs |

A scope (`for:`) is a `String` or an integer, usually a record's id. `42` and `"42"` are the same scope.

### In an endpoint

`require_feature` answers `404` before `call` runs unless the flag is on. `for:` is evaluated in the endpoint
for each request.

<!-- skip -->
```crystal
struct CheckoutEndpoint
  include Azu::Endpoint(Azu::Request, CheckoutPage)

  get "/checkout/new"
  require_feature :new_checkout, for: context.request.cookies["account"]?.try(&.value)

  def call : CheckoutPage
    CheckoutPage.new
  end
end
```

### In a template

```jinja
{% if feature("new_checkout", for=account_id) %}
  <a href="/checkout/new">Check out</a>
{% endif %}
```

### Stores

| Store | Keeps switches | Use |
|---|---|---|
| `Features::Store::Memory` | in the process | the default: development, specs, one node |
| `Features::Store::Redis` | in one Redis hash, `azu:features` | several nodes |

```crystal
require "azu"
require "azu/features"

module MyApp
  include Azu

  configure do |config|
    config.features.store = Azu::Features::Store::Redis.new
  end
end
```

`Store::Redis.new(url = default, key = "azu:features", ttl = 5.seconds)` reads `FEATURES_REDIS_URL`, then
`REDIS_URL`. A store of your own subclasses `Azu::Features::Store` (`get`, `put`, `delete`). Override
`update` too when several fibers or nodes switch flags: the default reads, then writes, so one of two concurrent
switches can be lost.

## Behavior

A flag is decided by the first of these that says something:

1. `FEATURE_<NAME>` in the environment (`FEATURE_NEW_CHECKOUT=true`). It decides for every scope.
2. The runtime switch for the scope asked about.
3. The runtime switch for everyone.
4. A percentage, from `rollout` or else from the definition.
5. The definition's `default`.

- **Percentages.** A scope is on when a hash of the flag's name and the scope falls below the percentage. The
  answer is the same on every node and after a restart, and raising the percentage keeps everyone who was
  already on. Asked without a scope, a percentage flag is off.
- **Environment.** A `FEATURE_<NAME>` value that is not a boolean (`true/false`, `1/0`, `yes/no`, `on/off`)
  raises `Configuration::BootError` when the app starts.
- **Redis.** Each node asks Redis about a flag at most once per `ttl` and uses the last answer in between, so
  a switch reaches the other nodes within `ttl`. `enable`, `disable` and `rollout` change the state Redis holds at that
  moment, not the cached one, so switches made on two nodes at once both count. While Redis cannot be reached the
  last known answer stays in use (the definition, when there is none) and a warning is logged; `enable`, `disable`,
  `rollout` and `reset` raise.
- **Unknown names.** `active?` raises `Azu::Features::UnknownFeature`: a typo is an error, not a flag that is
  quietly off.
- **Apps.** Definitions and the store belong to the configuration (`config.features`), so two `Azu::App`s in
  one process have separate flags.
- **Dev dashboard.** With `azu/dev` the dashboard's Features tab lists the flags, whether each is on and what decides it. It also
  switches a flag for everyone, and creates one: in the running app and in `src/initializers/features.cr`.
- Switches for single scopes are kept in the flag's own record: use them for hundreds of scopes, not for
  millions. Use a percentage for that.
- No scheduling, and no audit trail of its own. Outside development, switch flags from a console, a task, an endpoint of your own, or the
  [remote dashboard](../../how-to/deployment/change-production.md), which records each switch.

## See also

- [Use feature flags](../../how-to/deployment/use-feature-flags.md)
- [Azu::Env](../configuration/env.md)
- [Redis](redis.md)
