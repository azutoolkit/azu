# Security review: scope and sign-off

This is the working document for [azutoolkit/azu#288](https://github.com/azutoolkit/azu/issues/288). **No independent
review has been signed off yet.** The audit recorded below was made by Claude, which also wrote much of the reviewed code:
it prepares the review and does not replace it.

## Sign-off

A person who did not write the change fills this in. #288 stays open until the result is "approved" and no finding rated
high or critical is open.

| | |
| --- | --- |
| Reviewer | |
| Relation to the project | |
| Commit reviewed | |
| Dates and timebox | |
| Not covered when the timebox ended | |
| Result (approved, or findings listed) | |

**Recording findings.** Low and medium findings become public issues with a severity. High and critical ones are reported
as [`SECURITY.md`](../SECURITY.md) says, never in a public issue. This page may therefore not list everything that is known:
ask the maintainer for open private reports before signing.

## What to check

| Area | Claims to verify | Code | Specs |
| --- | --- | --- | --- |
| Proxy trust | `X-Forwarded-*` are believed only from a peer in `TRUSTED_PROXIES`; a catch-all block, a missing peer and a Unix socket establish no trust | `src/azu/handler/client_address.cr`, `security_headers.cr`, `throttle.cr`; `src/azu/helpers/context.cr` | `spec/azu/handler/throttle_proxy_spec.cr`, `ip_spoofing_spec.cr`; `spec/azu/default_stack_spec.cr` |
| Static files | nothing outside the public root or below an `except` entry is sent or listed, through symlinks, dot segments, case, encodings, backslashes or trailing dots; no redirect leaves the site | `src/azu/handler/static.cr` | `spec/azu/handler/static_spec.cr` |
| CSRF | a state-changing request needs a valid token, and an `Origin` or `Referer`, when sent, that is the app's own or one CORS lists by name | `src/azu/handler/csrf.cr`, `cors.cr` | `spec/azu/handler/csrf_spec.cr`, `csrf_body_spec.cr`, `csrf_secret_spec.cr`, `cors_origin_spec.cr`; `spec/browser/security.cjs` |
| WebSocket origin | an upgrade from another origin gets 403 before the channel is created, for channels and for Spark | `src/azu/channel.cr`, `src/azu/channel/upgrader.cr`, `src/azu/spark/connection.cr` | `spec/azu/channel_upgrade_spec.cr`, `spec/integration/websocket_spec.cr`; `spec/browser/security.cjs` (channels, not Spark) |
| Error pages | outside development no exception message, backtrace, file path, request header or setting reaches the client, in any format | `src/azu/handler/rescuer.cr`, `src/azu/response.cr`, `src/azu/templates/error.html` | `spec/azu/handler/error_bodies_spec.cr`, `rescuer_spec.cr` |

Run the browser scenarios with `SPARK_BROWSER_REQUIRED=1 spec/browser/run.sh` (its header lists the requirements), and the
specs above with `crystal spec <files>`.

## The preparatory audit (not independent)

Made in December 2026 on `f902b67`, by reading the files above and by sending raw requests to a small app running with
`CRYSTAL_ENV=production`, with and without `TRUSTED_PROXIES`. What was tried, and held:

- **Proxy trust:** forwarded host, scheme and address changed nothing without `TRUSTED_PROXIES`, including HSTS.
- **Static files:** 52 request targets (symlinks out of the root, to a sibling with the same prefix and into an excluded
  directory; plain, encoded and doubly encoded dot segments; case, trailing dot and space; backslash; NUL; overlong UTF-8;
  `//host` and `/\host` redirects; CR LF in the path). None sent a file it should not, left the site or added a header.
- **CSRF:** foreign, `null`, empty, look-alike, userinfo and duplicate origins, foreign and empty referers, a token in the
  query string, a lower-case method and a method override were all refused.
- **WebSocket origin:** the same kinds of origin, and two `Origin` headers in either order, were refused.
- **Error pages:** 25 answers (five paths in five formats) held no exception message, cause, file, cookie or token.

Findings recorded publicly, all low:

- [azutoolkit/azu#425](https://github.com/azutoolkit/azu/issues/425): hidden files with a served extension are sent
- [azutoolkit/azu#426](https://github.com/azutoolkit/azu/issues/426): the first `X-Forwarded-Host` or `-Proto` value is taken unchecked
- [azutoolkit/azu#427](https://github.com/azutoolkit/azu/issues/427): the WebSocket origin check ignores a trusted `X-Forwarded-Host`

**Not covered:** HTTP/2 and HTTP/3 (their own listeners), Windows and case-insensitive file systems, a real TLS proxy, the
time between a static file's path check and its opening (untrusted writers in the public directory are outside the threat
model, see [`V1_READINESS.md`](../V1_READINESS.md)), sessions, authentication, uploads, and running with `CRYSTAL_ENV`
unset behind a proxy on the same machine, where the development error page is reachable.
