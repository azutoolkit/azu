# Azu v1 release record

Azu [v1.0.0](https://github.com/azutoolkit/azu/releases/tag/v1.0.0) was released on 2026-10-28 from
[azutoolkit/azu#272](https://github.com/azutoolkit/azu/pull/272); the release before it was 0.10.5. This page
records what that release changed, how it was checked and which gate was not met. It does not certify a
deployment. Later versions are on the [releases page](https://github.com/azutoolkit/azu/releases). The release
workflow owns version numbers: do not edit `shard.yml` or tag a release by hand.

## Changes in the release

- Forwarded host and scheme now have one trust boundary across CSRF, WebSocket origin checks,
  template helpers and automatic HSTS. Only configured IP/CIDR peers may supply them. Five new
  regressions failed against the previous implementation and passed with the fix.
- Static files and directory indexes resolve symlinks before serving them. Targets outside the
  public root or within an excluded path are refused, and listings omit excluded names and aliases.
  The public root itself can still be a deployment symlink. Public files must remain controlled by
  the deployment; path validation is not protection against concurrent untrusted filesystem writes.
- Releases depend on Spark client tests and reproducible generated artifacts, in addition to the
  existing Crystal and documentation gates. Non-release CI jobs have read-only repository access;
  only the release job receives write permission.
- Session guidance now requires pooled Redis connections and an inner rescuer after the session
  handler. The runnable `playground/redis_sessions` example pins the tested session revision and
  exercises real Redis persistence, CSRF, error-response cookie preservation and concurrent visitors.
  Both Crystal CI jobs run this isolated integration suite before release.
- Opt-in `azu-ecr` and `azu-min-ecr` benchmark fixtures render the exact shared ECR template through
  Azu's existing endpoint/response path. The default benchmark continues to use Crinja.

## Deployment migration

List the reverse proxy's exact address or CIDR in `TRUSTED_PROXIES`, and configure it to overwrite
`X-Forwarded-Host` and `X-Forwarded-Proto`. Missing peers, UNIX sockets and unlisted addresses do not
establish proxy trust. Each application's default stack captures that application's proxy list.
Keep assets within the public root instead of linking to files elsewhere. See the updated
[breaking changes](docs/reference/breaking-changes.md) and
[production configuration](docs/how-to/deployment/configure-production.md).

## Validation

These are the local results from before the release, on Crystal 1.22.1, Node 24, PostgreSQL 17 and Redis 8.
Hosted CI uses PostgreSQL 16, Redis 7, Node 22 and both the pinned and latest Crystal compiler; its results are
under [Hosted CI evidence](#hosted-ci-evidence).

- Proxy/security compatibility suite after the fix: 109 examples, no failures/errors/pending.
- Static-file suite after the fix: 339 examples, no failures/errors/pending.
- Combined CSRF/body/throttle regression check: 181 examples, no failures/errors/pending.
- Threaded CI selection: 23 examples, no failures/errors/pending.
- Spark: 269 tests pass; build and TypeScript declarations pass; generated files have no diff.
- Ameba: 178 files, no findings. Formatting and whitespace checks pass.
- Playground application builds and all playground examples type-check.
- Documentation inventory and links pass (108 files, no problems or unlinked pages).
- Documentation compilation: 661 snippets, zero failures.
- Optimized production build and smoke checks pass: health JSON, request IDs, security headers,
  ignored untrusted forwarded scheme, sanitized error response, and clean SIGTERM exit.
- Final full suite, with PostgreSQL, Redis and cross-process scaling enabled: 3,375 examples,
  zero failures, zero errors and zero pending. The focused configuration/query-cache selection
  also passes all 27 examples.
- Redis session example: frozen dependency install and executable build pass; all 3 real Redis
  integration examples pass. Removing the inner rescuer produces the expected cookie-preservation
  failure; restoring it passes. The updated guides compile (9 checked snippets), all 108 documentation
  files pass link checks, and all 401 repository Crystal files pass formatting.

## Hosted CI evidence

| Job | v1.0.0: [`84bc2d1`](https://github.com/azutoolkit/azu/commit/84bc2d1cb87b62a081b927e3291349d74d087a70), [run](https://github.com/azutoolkit/azu/actions/runs/40742532252) | master on 2026-12-29: [`2aa013f`](https://github.com/azutoolkit/azu/commit/2aa013fe69d1fad43389738604d7105f33e5f96b), [run](https://github.com/azutoolkit/azu/actions/runs/52566452457) |
| --- | --- | --- |
| `test` | [passed](https://github.com/azutoolkit/azu/actions/runs/40742532252/job/123007631698) | [passed](https://github.com/azutoolkit/azu/actions/runs/52566452457/job/162646991380) |
| `test-latest` | [passed](https://github.com/azutoolkit/azu/actions/runs/40742532252/job/123007631718) | [passed](https://github.com/azutoolkit/azu/actions/runs/52566452457/job/162646991287) |
| `test-mt` | [passed](https://github.com/azutoolkit/azu/actions/runs/40742532252/job/123007631451) | [passed](https://github.com/azutoolkit/azu/actions/runs/52566452457/job/162646991288) |
| `spark-client` | [passed](https://github.com/azutoolkit/azu/actions/runs/40742532252/job/123007631796) | [passed](https://github.com/azutoolkit/azu/actions/runs/52566452457/job/162646991408) |
| `docs` | [passed](https://github.com/azutoolkit/azu/actions/runs/40742532252/job/123010184631) | [passed](https://github.com/azutoolkit/azu/actions/runs/52566452457/job/162646991160) |

The `v1.0.0` tag is on [`477b7b5`](https://github.com/azutoolkit/azu/commit/477b7b5c8a39aae6a8d80fa682a4c0fd66676e33),
the automated version commit. It is marked `[skip ci]`, so the tested commit is its parent, `84bc2d1`.

The master column is the newest run, when this was written, in which all five jobs ran. A push skips the jobs its
changes do not need (one that leaves the client alone usually skips `spark-client`), so a later green run may
show fewer. See the [current master runs](https://github.com/azutoolkit/azu/actions/workflows/crystal.yml?query=branch%3Amaster).

## Local deployment and performance evidence

The disposable local deployment used Nginx TLS, two production-mode Azu processes, encrypted Redis
sessions and PostgreSQL. All 45 readiness checks passed, covering proxy trust, authentication/session
behavior, coordinated key replacement, dependency outages, logical backup/restore, SQL migration
locking/rollback, local telemetry and graceful shutdown. This validated the tested topology, not an
external application or identity provider. Two configuration findings are now documented and exercised
by the Redis example: a shared unpooled connection failed concurrent session reads, and rendering an
endpoint error outside session middleware replaced the authenticated cookie.

The extended mixed workload completed 305,818 measured requests and retained all 15,289 acknowledged
writes, with zero request errors. The 64-client, 128-client and 64-client soak stages **failed** the
provisional p95 <=250ms target (255.91ms, 370.62ms and 272.03ms). The 16-client recovery stage returned
to p95 35.51ms. CPU quota throttling and a sequential scan in the sample application's count query were
observed. These results do not establish maximum framework capacity or a production SLO; an agreed latency
objective and a new load test are tracked in [azutoolkit/azu#287](https://github.com/azutoolkit/azu/issues/287).

The framework comparison completed 120 repetitions and 43,321,560 requests without errors; 18 of 24
rows exceeded 5% relative standard deviation. The separate same-session template comparison completed
35 repetitions and 13,276,721 requests without errors. Default-stack Azu ECR had median throughput
50,178 requests/s versus Crinja's 11,034 (4.55x), and median-run p99 2.35ms versus 9.74ms. These are
indicative shared-machine observations with the driver's noise flag retained, not framework rankings
or publishable dedicated-machine benchmark claims. ECR and Crinja were measured with the same default
middleware; the other ECR fixtures used the same template. Competitor versions were repository pins.

The committed [evidence summary](release/v1-evidence.json) records run IDs, source identities, counts,
checks and limitations of the local runs; it predates the hosted results above. The raw logs, source patches and
charts were not committed. The full-suite result above is for the hardened framework commit, before the
documentation, example and benchmark additions; hosted CI ran on the final commit including them.

## Release gates

- [x] Resolve configuration/CQL and static-file pending cases; full framework suite has zero pending.
- [x] Document the observed Redis/session error-handling requirements and add a runnable integration example.
- [x] Add and validate the compiled ECR benchmark variants; preserve noisy/failed performance outcomes.
- [x] Commit and push the finalized release-review changes: the branch of
  [azutoolkit/azu#272](https://github.com/azutoolkit/azu/pull/272), deleted since.
- [x] Open the release PR: [azutoolkit/azu#272](https://github.com/azutoolkit/azu/pull/272), merged on 2026-10-28.
- [ ] **Not done:** obtain review of the proxy/static-file migrations and session guidance. The pull request was
  merged by its author with no review recorded on GitHub. An independent review is tracked in
  [azutoolkit/azu#288](https://github.com/azutoolkit/azu/issues/288).
- [x] Require successful hosted `test`, `test-latest`, `test-mt`, `spark-client` and `docs` checks: they passed on
  the pull request's [last commit](https://github.com/azutoolkit/azu/actions/runs/40741388454) and again on
  [master](https://github.com/azutoolkit/azu/actions/runs/40742532252) before the release.
- [x] Merge while preserving `(MAJOR)` in the release-triggering commit message:
  [`84bc2d1`](https://github.com/azutoolkit/azu/commit/84bc2d1cb87b62a081b927e3291349d74d087a70).
- [x] Verify the automated version commit
  ([`477b7b5`](https://github.com/azutoolkit/azu/commit/477b7b5c8a39aae6a8d80fa682a4c0fd66676e33)), `v1.0.0` tag and
  [published GitHub release](https://github.com/azutoolkit/azu/releases/tag/v1.0.0).

The workflow owns the version bump. Do not push directly to master, manually tag, or treat local results
as a substitute for unavailable hosted check/review status.

## Deployment requirements outside this release

A green local run is evidence for framework behavior, not an enterprise certification. Before
publishing, require hosted CI on the reviewed commit and review the migrations above. Applications using
the release must validate their own TLS/proxy topology, secret rotation, authentication/session integration,
backups and recovery, database migration procedure, observability and load/latency objectives.
Any contractual support window, compliance standard or SLA must be agreed by the maintainer;
this patch introduces no such commitments. Browser acceptance testing and an independent security
review had not been performed when v1.0.0 was released. Since then:

- **Browser scenarios:** the scripts in [`spec/browser/`](spec/browser/run.sh) run in CI
  ([`browser.yml`](.github/workflows/browser.yml)), and a failure holds back a release. They cover CSRF, cross-origin
  forms, WebSocket origins, `TRUSTED_PROXIES` and a Spark page across a server restart. Each check also has
  a control with its setting changed or its protection removed, where the outcome must be the opposite.
- **Independent security review:** still not performed. Its scope, the checks to repeat and the open sign-off are in
  [`release/security-review.md`](release/security-review.md).

The former configuration and CQL pending cases are now executable regressions. Configuration checks
verify independent production/staging instances and restore the process environment. The CQL test uses
channels to hold one request open while another completes, checking both request IDs and counters.
Development/CI require CQL 0.0.925 or newer. Request-cache diagnostics reject older process-wide tracker
implementations at construction; a compatibility probe against CQL 0.0.578 confirmed rejection without
resolving a lazy provider, while ordinary middleware still initialized. The static-file pending cases
were also replaced by active tests.

Live deployment validation is deferred at the user's request. No live application's infrastructure or
operational guarantees are claimed by this review.
