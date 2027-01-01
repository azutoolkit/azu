---
description: "Azu::Verify: check the durable runs and the route access rules of an app without running them, the models step of azu verify."
---

# Verify

`require "azu/verify"` checks the parts of an app that are plain data:
- the durable runs it declares with `Azu::Runs.define` ([Runs](runs.md));
- the access rules of its routes, mounted apps included ([Auth](auth.md), [Agents](agents.md)).

Nothing runs. Each run's steps, waits and compensations are read from its definition, and each route's rules from its
`RouteOptions`. That is why the checks are exact: they find a missing timeout or a missing MFA rule every time, not
only when a test reaches them. `azu verify` prints the findings in its `models` step and fails on any error that
nothing exempts. Requiring the file does no work.

<!-- skip -->
```crystal
require "azu"
require "azu/runs"
require "azu/verify"

Azu::Verify.findings.each { |finding| puts finding.line }
# error   runs.waits ship-order/paid: wait_for :paid waits for its signal with no timeout, and the run has none: ...
# warning access.agent_writes POST /api/posts: changes something, is open to agents and does not `require_delegation`: ...
```

## The checks

| Check | Severity | Finds |
| --- | --- | --- |
| `runs.ends` | error | A run whose `continue_as_new` has no `only_if` and no `max_runs`. Also runs that start each other as child workflows, in a cycle, with no condition on the way. Neither chain ever ends |
| `runs.waits` | error | A `wait_for` or `approval` step with no `timeout:`, in a run with no timeout and outside a scope with one. It can wait forever |
| `runs.compensation` | warning | In a run that declares any `compensate:`, an activity without one that runs before a later step. When the later step fails, what it did is not undone. The `<id>-decision` step azu adds after an approval is not counted |
| `access.admin_mfa` | error | A route that needs a privileged role but not MFA. With `c.auth.roles` set in the app that declares the route, a role above a privileged one counts too |
| `access.agent_writes` | warning | A `POST`, `PUT`, `PATCH` or `DELETE` route that invites agents (`agents_allowed!`, or an `mcp_tool`) without `require_delegation`. An agent can then make the change for no person |
| `access.public_writes` | warning | A public write route that also skips the CSRF check (`csrf_exempt!`). Any page on the web can call it; make sure it checks a signature or a token itself |

Each route is read with the requirement that applies to it. That is its own requirement, its scope's or its
endpoint's, else the `c.auth` default for its verb (`Router::Route#effective_requirement`). The `HEAD` route azu adds
beside each `GET` has the same rules, so it is not listed.

A [mounted app](../../how-to/apps/mount-an-app.md) serves its routes with its own configuration, so they are read with
that app's `c.auth`: its verb defaults and its role hierarchy, not those of the app it is mounted in.
`privileged_roles` is one list for all of them.

The run checks find nothing when azu/runs is not loaded.

## API

| Call | Answers |
| --- | --- |
| `Verify.findings(app = App.default, config = Verify.config)` | `Array(Verify::Finding)`, sorted by check and subject |
| `Verify.ok?(findings)` | True when no finding is a non-exempt error |
| `Verify.to_json(app)` | `{"v": 1, "ok": ..., "findings": [...]}` |
| `Verify.print(io = STDOUT, app)` | `Verify::MARKER` (`AZU_VERIFY_JSON:`) and the document on one line: what `azu verify` reads |
| `Verify::Workflows.findings(definitions)` | The run checks on a list of `JoobQPro::Workflows::Definition`s, for a spec |
| `Verify.configure { \|c\| ... }` | Changes the configuration below |
| `Verify.exempt(check, subject, because)`, `Verify.rule(name) { \|route\| ... }` | The same as `exempt` and `rule` in `configure` |

`Verify::Finding` has:
- `check`;
- `subject`: a run (`deploy`), a step (`deploy/ship`) or a route (`POST /posts`);
- `message`;
- `severity`: `Verify::Severity::Error` or `Warning`;
- `handler`: the endpoint's type name, for a route;
- `exempt`: the reason, when something exempted it.

`failing?` is true for an error with no exemption. `line` is the finding written for a person.

### Configuration

| Setting | Default | Notes |
| --- | --- | --- |
| `privileged_roles` | `["admin"]` | The roles `access.admin_mfa` protects |
| `checks` | every check in `Verify::CHECKS` | The built-in checks to run |
| `exempt(check, subject, because:)` | | Mutes `check` for `subject`: a run, `run/step`, `METHOD /pattern` or an endpoint type name. `*` matches any characters, and the reason is required. The finding is still listed, with `exempt` set, and does not fail |
| `rule(name) { \|route\| ... }` | | A check of your own, run on every route (a `Verify::Route`: `method`, `pattern`, `handler`, `options`, `requirement`, `write?`). The block answers a sentence for what is wrong, or nil. Its findings are errors |

On an endpoint, the `Azu::Verify::Exempt` annotation does what `exempt` does, for that endpoint's routes:

<!-- skip -->
```crystal
@[Azu::Verify::Exempt("access.agent_writes", because: "agents here work for the organization, not for a person")]
struct ApiChangesetsEndpoint
  include Azu::Endpoint(ChangesetRequest, ChangesetResponse)
  mcp_tool "submit_changeset"
  # ...
end
```

```crystal
require "azu"
require "azu/verify"

Azu::Verify.configure do |c|
  c.privileged_roles = ["admin", "billing"]
  c.exempt "access.public_writes", "POST /webhooks/*", because: "each webhook checks its provider's signature"
  c.rule("app.no_deletes") { |route| "deletes are soft here: use POST .../archive" if route.method.delete? }
end
```

`Azu::Verified`, defined in core, marks a type that `azu verify`'s `verified` step holds to stricter rules. At run
time it does nothing.
