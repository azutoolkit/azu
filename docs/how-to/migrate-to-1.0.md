---
description: "Upgrade from Azu 0.9 to the current 1.x release."
---

# Migrate to 1.0

Before you start: your app runs on Azu 0.9 and its specs pass. Details are in
[Breaking changes](../reference/breaking-changes.md#100), which also lists what later 1.x releases changed: read the entries
above 1.0.0 too.

## 1. Raise the requirement

```yaml
dependencies:
  azu:
    github: azutoolkit/azu
    version: ~> 1.6
```

Run `shards update azu`. Crystal 1.22.1 or newer is required.

## 2. Trust your proxy

Forwarded headers are read only from `config.trusted_proxies` (or `TRUSTED_PROXIES`):

```crystal
require "azu"

module MyApp
  include Azu

  configure do |config|
    config.trusted_proxies = ["10.0.0.0/8"]
  end
end
```

## 3. Set the environment

`start` refuses to boot when `CRYSTAL_ENV` is unset on a public host, or when only one of `SSL_CERT` and
`SSL_KEY` is set. `staging` is strict: it needs `CSRF_SECRET` and `SPARK_SECRET`. Declare your own:

```crystal
require "azu"

Azu::Env.require_at_boot("DATABASE_URL", "SESSION_SECRET")
```

## 4. Check CSRF

Cross-site `Origin` headers are refused, and `?_csrf=` is ignored: send the token as `X-CSRF-TOKEN` or the
`_csrf` field. If a proxy rewrites `Host`, fix it or turn the check off:

```crystal
require "azu"

csrf = Azu::Handler::CSRF.new(check_origin: false)
```

## 5. Check security headers

`Permissions-Policy`, `Cross-Origin-Opener-Policy` and `Cross-Origin-Resource-Policy` are on by default. Pass
`nil` to drop one:

```crystal
require "azu"

headers = Azu::Handler::SecurityHeaders.new(hsts: :auto, cross_origin_resource_policy: nil)
```

## 6. Removed

- `exception_page` shard: add it to your `shard.yml` if you call it directly.
- Static files and symlinks outside `public/` are refused.

## See also

- [Breaking changes](../reference/breaking-changes.md)
- [Configuration options](../reference/configuration/options.md)
- [Deploying to production](../tutorials/deploying-to-production.md)
