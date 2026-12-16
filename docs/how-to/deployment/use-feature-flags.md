---
description: Ship code behind a flag, turn it on for one account, roll it out by percentage, and remove the flag when it is done.
---

# Use feature flags

Before you start: an Azu app. Redis only when more than one node serves it.

{% stepper %}
{% step %}
#### Define the flag

In an initializer that runs at boot:

<!-- prelude -->
```crystal
require "azu"
require "azu/features"

module MyApp
  include Azu
end

Azu::Features.define :new_checkout, description: "The one-page checkout"
```

A flag is off until something turns it on. A check of a name that was never defined raises, so a typo cannot
hide a feature.
{% endstep %}

{% step %}
#### Put the code behind it

In code:

```crystal
def checkout_path(account_id : Int64) : String
  Azu::Features.active?(:new_checkout, for: account_id) ? "/checkout/new" : "/checkout"
end
```

On an endpoint, `require_feature :new_checkout` answers `404` while the flag is off. In a template:

```jinja
{% if feature("new_checkout", for=account_id) %}...{% endif %}
```
{% endstep %}

{% step %}
#### Turn it on for one account, then for a share

```crystal
Azu::Features.enable(:new_checkout, for: 42)
Azu::Features.rollout(:new_checkout, 10)
```

An account keeps its answer as the percentage grows: 10% then 50% never turns anyone off who was on.
{% endstep %}

{% step %}
#### Turn it on for everyone, then remove it

```crystal
Azu::Features.enable(:new_checkout)
```

When the old path is gone, delete the checks and the definition. The compiler does not find leftover checks:
they raise `UnknownFeature` when they run, so remove the checks first and the definition last.
{% endstep %}
{% endstepper %}

## Share switches between nodes

The default store is the process's memory. With several nodes, keep the switches in Redis:

```crystal
module MyApp
  configure do |config|
    config.features.store = Azu::Features::Store::Redis.new
  end
end
```

A switch reaches the other nodes within five seconds.

## Decide a flag from the environment

`FEATURE_NEW_CHECKOUT=true` (or `false`) decides the flag for everyone, whatever was switched at runtime. Use it
to keep a feature off in one environment, or as a kill switch that needs no console.

## Test both sides

<!-- skip -->
```crystal
it "sends accounts with the flag to the new checkout" do
  Azu::Features.with(:new_checkout) do
    checkout_path(42).should eq "/checkout/new"
  end
  Azu::Features.with(:new_checkout, false) do
    checkout_path(42).should eq "/checkout"
  end
end
```

## See also

- [Feature flags](../../reference/api/features.md)
- [Scale horizontally](scale-horizontally.md)
