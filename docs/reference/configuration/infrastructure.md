# Declared infrastructure

`Azu.infrastructure` lists what the application needs beside its own code. It names environment variables; it holds no
address and no secret, and creates nothing.

```crystal
require "azu"

Azu.infrastructure do
  database :main, url: "DATABASE_URL", engine: :postgres
  redis :jobs, url: "REDIS_URL"
  secret "STRIPE_KEY"
end
```

| Declaration | |
| --- | --- |
| `database :name, url: "VARIABLE", engine: :postgres` | A database. `engine` is `:postgres`, `:mysql` or `:sqlite`; without it any address is accepted |
| `redis :name, url: "VARIABLE"` | A Redis server |
| `secret "VARIABLE"` | A secret that `Azu::Env.secret` does not read already |

A name has up to 30 lower-case letters, digits and underscores, starts with a letter, and is declared once.

## At boot

`Azu::App#start` checks the declarations before it binds:

- **A variable that is not set** is an `Azu::Env::MissingError` that names every missing one, together with those of
  [`Azu::Env.require_at_boot`](env.md#boot-checks-and-secrets).
- **An address of another kind**, such as a `mysql://` address in the variable of a PostgreSQL database, is an
  `Azu::Configuration::BootError`. The message names the variable and never the address.

Both are errors in a strict environment (`production` and `staging` by default) and warnings elsewhere. Nothing is
connected to: a server that is down is for the [health check](../../how-to/deployment/configure-production.md) to report.

## What reads it

- The **Catalog** tab of the development dashboard has a card *Infrastructure*: each declaration, its variable, and
  whether that is set. `/dev-dashboard/catalog.json` has the same under `sections.infrastructure`.
- Tools can read it from the source, without compiling the application. So the block takes only these three words, and
  every argument is a literal: `secret name` with a variable does not compile.
- `Azu::Infrastructure.resources` answers the declarations to your own code.

## What it does not do

It does not connect the application to anything. `CQL.configure`, `Azu::Redis` and the others read their variables as
before; the declaration says that they have to be there.
