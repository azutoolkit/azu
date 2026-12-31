# Remote dashboard

`require "azu/dev/remote"` lets a person look at the [dev dashboard](azu-dev.md) of a **deployed** app, for a while, after somebody
else approved it. The app draws the page itself and serves it on a private listener, never on its public port. It is read-only.

To set it up, see [Inspect production from your machine](../../how-to/deployment/inspect-production.md).

## Configuration

`config.remote_dashboard` (`Azu::Dev::Remote::Configuration`). The listener runs only when the app requires the module **and** the
process has `REMOTE_DASHBOARD_ENABLED=true`.

| Property | Variable | Default | What it is |
| --- | --- | --- | --- |
| `enabled?` | `REMOTE_DASHBOARD_ENABLED` | `false` | The switch. `disable` turns it off in a running process |
| `url` | `REMOTE_DASHBOARD_URL` | | The name of this deployment, an `https` address without a path. It is the audience of the token; nothing has to answer there. Give staging and production different ones |
| `app_name` | `REMOTE_DASHBOARD_APP` | host of `url` | What the page calls the app |
| `host`, `port` | `REMOTE_DASHBOARD_HOST`, `REMOTE_DASHBOARD_PORT` | `127.0.0.1`, `7070` | An address of the machine, not a name |
| `tls_cert`, `tls_key` | `REMOTE_DASHBOARD_TLS_CERT`, `REMOTE_DASHBOARD_TLS_KEY` | | PEM files; needed on any address but loopback |
| `authority` | `REMOTE_DASHBOARD_AUTHORITY` | | The `https` address of the OAuth server that issues the tokens |
| `client_id`, `client_secret` | `REMOTE_DASHBOARD_CLIENT_ID`, `REMOTE_DASHBOARD_CLIENT_SECRET` | | With these the app asks `/oauth/introspect` whether a token still holds |
| `max_sessions` | | `2` | People who may look at one instance at a time |
| `idle` | | 2 minutes | A session nobody uses for this long ends |
| `page_ttl` | | 10 seconds | How long a drawn page is given again |
| `call_sites?` | | `false` | Note the line of the app behind each statement. It walks the stack on every query |

`App#start` raises `Configuration::BootError`, with nothing bound, when:

* the listener's address is public, or `0.0.0.0`;
* it is not loopback and there is no certificate;
* the deployment has no `url`, or Authority's address or credentials are missing;
* no `config.on_audit` callback is registered;
* the `authly` shard is not loaded: it checks the proof of each request;
* the app runs in development, where `Handler::DevDashboard` is the way.

## Requests

| Request | Answer |
| --- | --- |
| `GET /.well-known/azu-dashboard` | `{v, url, app, instance, path}`, without a token |
| `POST /session` | Starts a session: `201` with `person`, `scopes`, `ends_at`, `instance`, `environment`; `409 busy` |
| `DELETE /session` | Ends it: `204` |
| `GET /dev-dashboard`, `/errors.json`, `/errors/<id>[.json]`, `/traces.json`, `/traces/<id>[.json]`, `/catalog.json`, `/catalog/box[.json]?name=<box>`, `/mermaid.js` | The page and what belongs to it; `409 no_session` without a session |

Everything else is `404`. All but the first need `Authorization: DPoP <token>` and a `DPoP` proof (RFC 9449) whose `htu` is
`<url>/<instance><path>`, so a proof works on one instance only. The token must be active, name `url` in its audience, have the scope
`dashboard:observe`, be bound to a key and belong to a person: one an agent uses is refused. A refusal is `401`.

The answer of the OAuth server is believed for 15 seconds. That is how long a revoked session can go on. When the server does not
answer, the dashboard answers `503`.

## What is shown

The bar on top names the environment, the app, the instance, the person and the time left.

* **Left out:** the CQL Runner, the REST client, the SQL editor and the rows of tables, clearing metrics, running tasks, switching flags, showing or
  saving settings, mail previews and the bodies of mail.
* **Panels of your own:** only the ones declared with `Azu::Dev.panel(..., remote: true)`, and their buttons do nothing.
* **Collected:** server errors and background jobs as long as the listener runs; requests, traces, statements, cache operations and
  mail outcomes from the start of a session. They are forgotten when the last session ends. The stores are the bounded ones of the
  dashboard.

Values are taken out before anything is stored:

| Kept | Example |
| --- | --- |
| A path without its query; parts that are not words or ids are replaced | `/users/[value]` |
| A statement without literals, comments and parameters | `SELECT * FROM users WHERE name = ?` |
| The namespace of a cache key | `user:[value]` |
| An error's class, frames and cleaned message | `token=[value]` |

Headers, cookies, parameters and bodies are never kept.

{% hint style="warning" %}
A message of an exception or a job is free text. Azu takes out what looks like a value (quotes, addresses, tokens, long numbers), but it
cannot know every secret a program may write into a sentence. Treat the page as internal.
{% endhint %}

## Audit

`config.on_audit` gets `dashboard.session_start` and `dashboard.session_end`, with the person as principal and the session's id as
`request_id`. The end has the reason in `error_code`: `left`, `expired`, `idle`, `revoked`, `replaced`, `disabled` or `stopped`. When the
callback raises on the start, the session does not start (`503 audit_failed`). The same lines go to the log `azu.dashboard`.

## Cost

With the variable unset: none. With it set and nobody looking: the monitor is a comparison per request, and an error or a job is
cleaned and stored. During a session each request is timed and traced. Pages are drawn on a thread of their own, one at a time, so
the requests of the app do not wait for them.

## Limits

* A session shows one instance. Behind a load balancer, connect to an instance, not to the balancer.
* Nothing from before the session but errors and jobs, and those only since the process started.
