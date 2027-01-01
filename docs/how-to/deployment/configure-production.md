---
description: Configure your Azu application for production deployment.
---

# Configure production

## Environment configuration

Azu reads its settings from environment variables when the configuration is built, so a production process is
configured by its environment and not by code. The environment is selected with `CRYSTAL_ENV` (`AZU_ENV` is
ignored):

```bash
CRYSTAL_ENV=production
HOST=0.0.0.0
PORT=4000
```

| Variable | Default | Meaning |
|---|---|---|
| `CRYSTAL_ENV` | `development` | `development`, `test`, `pipeline`, `staging`, `production`, ... Unset with a non-loopback `HOST`, `start` refuses to boot (`AZU_ALLOW_DEV_ON_ANY_HOST=true` serves the development pages anyway) |
| `AZU_STRICT_ENVS` | `production,staging` | the environments in which a missing secret or boot variable is an error, not a random fallback or a warning |
| `HOST`, `PORT` | `127.0.0.1` in `development`, `0.0.0.0` otherwise; `4000` | where the server listens |
| `TRUSTED_PROXIES` | empty | comma separated addresses and CIDR blocks of the reverse proxies whose `X-Forwarded-*` headers are believed (template variables, `Throttle`, CSRF, WebSocket origin checks and automatic HSTS) |
| `PORT_REUSE` | `true` | `SO_REUSEPORT` on the listening socket, so several processes can share the port |
| `SERVER_THREADS` | `1` | threads that serve connections; above 1, handlers run at the same time, see [Threads](../../reference/configuration/options.md#threads) |
| `TEMPLATE_HOT_RELOAD` | on in `development`, `test`, `pipeline` | re-read changed template files |
| `TEMPLATES_PATH` | see [templates](../templates/render-html-templates.md) | comma separated template directories |
| `SERVER_HEADER_TIMEOUT`, `SERVER_READ_TIMEOUT`, `SERVER_WRITE_TIMEOUT`, `SERVER_KEEP_ALIVE_TIMEOUT` | `10`, `30`, `60`, `60` | seconds a connection may be slow, see [Connection limits](../../reference/configuration/options.md#connection-limits) |
| `SERVER_MIN_BODY_RATE`, `SERVER_MAX_CONNECTIONS` | `1024`, `10000` | slowest request body in bytes per second, and connections served at once |
| `SHUTDOWN_TIMEOUT` | `30` | seconds to wait for requests in flight on SIGTERM |
| `UPLOAD_MAX_FILE_SIZE` | `10485760` | bytes allowed per uploaded file, multipart text field, urlencoded body and JSON body |
| `UPLOAD_MAX_REQUEST_SIZE`, `UPLOAD_MAX_PARTS`, `UPLOAD_MAX_FILES` | `67108864`, `100`, `20` | bytes, parts and files allowed in one multipart request |
| `UPLOAD_MAX_PARAMS` | `1000` | `name=value` pairs allowed in one query string or urlencoded body |
| `THROTTLE_STORE`, `THROTTLE_REDIS_URL` | `memory`, `REDIS_URL` | where `Azu::Handler::Throttle` counts (`redis` shares the counters between instances) |
| `SSL_CERT`, `SSL_KEY` | empty | PEM files; TLS is on when both are set (one without the other refuses to boot) |
| `HTTP2_ENABLED`, `HTTP2_CLEARTEXT`, `HTTP2_MAX_CONCURRENT_STREAMS` | `true`, `false`, `100` | read with `require "azu/http2"`, see [Enable HTTP/2](enable-http2.md) |
| `HTTP3_ENABLED`, `HTTP3_PORT`, `HTTP3_ADVERTISED_PORT`, `HTTP3_MAX_CONNECTIONS`, `HTTP3_SECRET` | `false`, the TCP port, the port bound, `10000`, random | read with `require "azu/http3"` (experimental), see [Enable HTTP/3](enable-http3.md) |
| `CACHE_STORE`, `CACHE_REDIS_URL` | `memory`, | see [Redis cache](../caching/setup-redis-cache.md) |
| `JWT_SECRET`, `JWT_ISSUER`, `JWT_AUDIENCE` | random outside staging and production, where it is required; empty; empty | what `config.auth.jwt` uses when it is called without them, see [Authentication](../../reference/api/auth.md#options) |
| `SPARK_SECRET` | | signing secret for Spark live views, required in staging and production |
| `WEBSOCKET_ALLOWED_ORIGINS` | empty | comma separated origins allowed to open a channel |
| `WEBSOCKET_OUTBOX_CAPACITY`, `WEBSOCKET_WRITE_TIMEOUT` | `256`, `30` | frames a connection may have waiting before a peer that is not reading is closed, seconds one write may wait for the peer |
| `WEBSOCKET_IDLE_TIMEOUT`, `WEBSOCKET_MAX_SUBSCRIPTIONS` | `90`, `64` | seconds a silent connection is kept (at least twice the ping interval), topics one connection may subscribe to |

Settings you need in code are plain properties of the configuration:

```crystal
module MyApp
  include Azu

  configure do |config|
    config.template_hot_reload = config.env.development?
    config.shutdown_timeout = 20.seconds
    config.websocket.allowed_origins = ["https://app.example.com"]
  end
end

puts MyApp.env
```

## Secrets

Keep secrets out of the image and out of source control: pass them as environment variables (`docker run -e`,
`systemd` `EnvironmentFile=`, your platform's secret store). Azu itself reads `SPARK_SECRET`, `CSRF_SECRET` and
`JWT_SECRET`, each only when it is used;
register the ones the application reads with `Azu::Env.require_at_boot("SESSION_SECRET", "DATABASE_URL")`, and
`start` refuses to boot in production or staging naming every one that is missing, before it binds a port (a
warning in the other environments). `start` also refuses `SSL_CERT` without `SSL_KEY` (or the reverse), and a
server with `CRYSTAL_ENV` unset on a non-loopback host (see [Environments](../../reference/configuration/environments.md)).

`Azu::Handler::CSRF` reads `CSRF_SECRET` through [`Azu::Env.secret`](../../reference/configuration/env.md) when it is
built without a `secret_key:`.

{% hint style="warning" %}
In production and staging (`AZU_STRICT_ENVS`), building the handler without `CSRF_SECRET` raises
`Azu::Env::MissingError`; in other environments the handler uses a random key for the process and logs a warning, so
its tokens are rejected after a restart and by other instances. Set the same `CSRF_SECRET` on every instance.
{% endhint %}

An application generated with `azu new` reads `SESSION_SECRET` the same way (in development both come from its
git-ignored `.env`). Read secrets of your own with `Azu::Env.secret` too:

```crystal
csrf = Azu::Handler::CSRF.new # signs with CSRF_SECRET
session_secret = Azu::Env.secret("SESSION_SECRET")
```

Generate a value with `openssl rand -base64 48`.

For Redis sessions, use a connection pool and render endpoint errors inside the session handler so a
500 does not replace the authenticated session cookie. See [Use sessions](../middleware/use-sessions.md)
for the handler order and the tested Redis example. Changing the session encryption key in a coordinated
restart forces reauthentication; seamless rolling key rotation requires an explicit overlapping-key policy.

## Build for production

Create an optimized release build:

```bash
# Build with release optimizations
crystal build --release --no-debug src/app.cr -o bin/app

# Static linking (Alpine/Docker)
crystal build --release --static --no-debug src/app.cr -o bin/app
```

`azu new my_app --docker` writes a multi-stage `Dockerfile` that does the release build and a runtime stage with
`CRYSTAL_ENV=production`, a non-root user and a `HEALTHCHECK` on `/health`. See
[Deploy with Docker](deploy-with-docker.md).

## SSL configuration

Set `SSL_CERT` and `SSL_KEY` to the paths of a certificate and key and `start` listens with TLS
(`config.tls?`). Most deployments terminate TLS in a proxy instead and keep Azu on plain HTTP behind it.

## Security headers

The default handler stack already includes `Azu::Handler::SecurityHeaders` (`X-Content-Type-Options`,
`X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy`, `Cross-Origin-Opener-Policy`,
`Cross-Origin-Resource-Policy`, and `Strict-Transport-Security` for a year, subdomains included, when this app
terminates TLS or on the requests a trusted proxy forwards as `X-Forwarded-Proto: https`). A content security policy is only
sent when asked for. To add
handlers to that stack, pass them with `defaults: true`; when you pass your own handler array instead, list the
handler yourself:

```crystal
module MyApp
  include Azu
end

MyApp.start [
  Azu::Handler::RequestId.new,
  Azu::Handler::Logger.new,
  Azu::Handler::Rescuer.new,
  Azu::Handler::SecurityHeaders.new(hsts: true, content_security_policy: "default-src 'self'"),
  Azu::Handler::Static.new(fallthrough: true),
] of HTTP::Handler
```

List the proxy in `TRUSTED_PROXIES` (exact IP addresses or CIDRs), and configure it to overwrite
`X-Forwarded-Proto` and `X-Forwarded-Host`. A request from an unlisted or non-IP peer cannot supply
these values for CSRF, WebSocket scheme checks or automatic HSTS.

Behind a proxy that terminates TLS, `hsts: true` is right when the proxy does not forward `X-Forwarded-Proto`
(with it, `:auto` sends the header too); the headers are sent by the application on every response.

```crystal
module MyApp
  include Azu
end

MyApp.start [Azu::Handler::CSRF.new] of HTTP::Handler, defaults: true # inside the default stack, before Static
```

## Logging configuration

Requiring `azu` does not touch `Log`. Choose the backend at boot: Azu's formatter at `Debug`, or your own
level and backend. See [Add Logging](../middleware/add-logging.md) for a JSON backend.

```crystal
if Azu::CONFIG.env.production?
  Log.setup(:info, Log::IOBackend.new(formatter: Log::ShortFormat))
else
  Azu.setup_logging
end
```

## Health check endpoint

`Azu::Handler::HealthCheck` answers `GET /health` (and `HEAD`) before the request reaches the router: `200` with
`{"status":"ok"}` while every check passes and `503` naming the failing checks otherwise. A check that raises
counts as failing. Applications generated with `azu new` have a `/health` endpoint of their own, which the Docker
`HEALTHCHECK` calls; use the handler when you want the check to bypass the rest of the stack.

```crystal
module MyApp
  include Azu
end

database_ok = -> { true } # replace with a real probe, for example a `SELECT 1`

MyApp.start [
  Azu::Handler::HealthCheck.new(checks: {"database" => database_ok}),
  Azu::Handler::RequestId.new,
  Azu::Handler::Logger.new,
  Azu::Handler::Rescuer.new,
] of HTTP::Handler
```

## Graceful shutdown

`start` handles `SIGTERM` and `SIGINT` for you: it stops accepting connections, waits for the requests in flight
(up to `config.shutdown_timeout`, `SHUTDOWN_TIMEOUT` seconds, 30 by default), closes the Spark and PubSub
backends, the database and Redis pools, and returns. Give the process manager at least that long before it kills the process (`docker stop -t 40`,
`TimeoutStopSec=40` in systemd, `terminationGracePeriodSeconds` in Kubernetes).

{% hint style="warning" %}
Do not install your own signal traps for the same purpose.
{% endhint %}

```crystal
module MyApp
  include Azu

  configure do |config|
    config.shutdown_timeout = 20.seconds
  end
end
```

Open WebSocket connections are sent a close frame with code 1001 (going away) when shutdown begins and count as in
flight until the peer answers, within the same `shutdown_timeout`; streaming responses count as in flight until their
handler returns. See [Graceful shutdown](graceful-shutdown.md).

## Database connections

Where the pool settings go depends on which pool serves the schema:

- `Azu::CQL.schema` with a `postgres://` or `postgresql://` URL uses CQL's own engine pool by default. Size it with
  `pool_size`, `pool_min_size` and `checkout_timeout` on the URL; crystal-db's `max_pool_size` and
  `initial_pool_size` are translated to the first two, so
  `postgres://user:pass@host/db?initial_pool_size=5&max_pool_size=10` works too.
- `driver: :db` on `Azu::CQL.schema`, or `AZU_CQL_DRIVER=db`, selects crystal-db's pool instead. SQLite and MySQL
  always use it, and so does a schema made directly with `CQL::Schema.define`. It reads crystal-db's URL parameters
  (`initial_pool_size`, `max_pool_size`, `max_idle_pool_size`, `checkout_timeout`, ...).

When `Azu::CQL.schema` takes its URL from `Azu::CQL.configure { |c| c.db = ... }`, `c.pool.size` sets the size for
either pool, and parameters on the URL win. See the [Database dashboard](../../reference/database-dashboard.md)
reference and [Create models](../database/create-models.md#database-connection).

## Rate limiting

`Azu::Handler::Throttle` counts requests per client address. By default it keeps its counters in the memory of
the process, so each instance of a scaled deployment counts separately; `THROTTLE_STORE=redis` (on `THROTTLE_REDIS_URL`,
then `REDIS_URL`) makes every instance count together. Behind a load balancer list its address or
network in `TRUSTED_PROXIES` (or pass it as `trusted_proxies:`), or every visitor is counted as the load balancer
([Behind a reverse proxy](../../reference/handlers/built-in.md#behind-a-reverse-proxy)):

```crystal
module MyApp
  include Azu
end

MyApp.start [Azu::Handler::Throttle.new] of HTTP::Handler, defaults: true
```

A client over `threshold` requests (100) in `interval` seconds (5) is blocked for `duration` seconds (900) and
receives `429` with a `Retry-After` header.

## Production checklist

Before deploying:

- [ ] `CRYSTAL_ENV=production`
- [ ] Secrets (`SPARK_SECRET`, `SESSION_SECRET`, `CSRF_SECRET`, database credentials) come from the environment, and the application's own are registered with `Azu::Env.require_at_boot`
- [ ] Database migrations run
- [ ] TLS terminated by a proxy, or `SSL_CERT` and `SSL_KEY` set
- [ ] `SecurityHeaders` in the handler stack (the default stack has it); `hsts: true` behind a TLS proxy that does not forward `X-Forwarded-Proto`
- [ ] Logging configured
- [ ] `/health` answers and is wired to the load balancer
- [ ] Rate limiting where the API is public
- [ ] Shutdown grace period of the process manager is longer than `SHUTDOWN_TIMEOUT`

## See also

- [Deploy with Docker](deploy-with-docker.md)
- [Scale Horizontally](scale-horizontally.md)
