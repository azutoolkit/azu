# Remote dashboard

`require "azu/dev/remote"` lets the people on a list look at the [dev dashboard](azu-dev.md) of a **deployed** app, for a while. The app
draws the page itself and serves it on a private listener, never on its public port. It is read-only, unless the app lets certain things
be changed in [edit mode](#edit-mode). On request, somebody else has to approve each visit.

To set it up, see [Inspect production from your machine](../../how-to/deployment/inspect-production.md).

## Configuration

`config.remote_dashboard` (`Azu::Dev::Remote::Configuration`). The listener runs only when the app requires the module **and** the
process has `REMOTE_DASHBOARD_PEOPLE` or `REMOTE_DASHBOARD_ENABLED=true`.

| Property | Variable | Default | What it is |
| --- | --- | --- | --- |
| `enabled?` | `REMOTE_DASHBOARD_ENABLED` | `true` with `REMOTE_DASHBOARD_PEOPLE`, else `false` | The switch. Every value but `true` turns it off. `disable` turns it off in a running process |
| `url` | `REMOTE_DASHBOARD_URL` | | The name of this deployment, an `https` address without a path. What a person signs names it; nothing has to answer there. Give staging and production different ones |
| `app_name` | `REMOTE_DASHBOARD_APP` | host of `url` | What the page calls the app |
| `host`, `port` | `REMOTE_DASHBOARD_HOST`, `REMOTE_DASHBOARD_PORT` | `127.0.0.1`, `7070` | An address of the machine, not a name |
| `tls_cert`, `tls_key` | `REMOTE_DASHBOARD_TLS_CERT`, `REMOTE_DASHBOARD_TLS_KEY` | | PEM files; needed on any address but loopback |
| `approvals` | `REMOTE_DASHBOARD_PEOPLE`, `REMOTE_DASHBOARD_APPROVERS`, or `REMOTE_DASHBOARD_ISSUER` | | Who decides: `signed { }`, `oauth(...)`, or your own. With the first two variables it is the [people they list](#people-in-the-environment), with the last that OAuth server |
| `edit` | `REMOTE_DASHBOARD_EDIT` | | What may be changed in [edit mode](#edit-mode): `tasks`, `flags`, or both with a comma between |
| `max_sessions` | | `2` | People who may look at one instance at a time |
| `idle` | | 2 minutes | A session nobody uses for this long ends |
| `page_ttl` | | 10 seconds | How long a drawn page is given again |
| `call_sites?` | | `false` | Note the line of the app behind each statement. It walks the stack on every query |

`App#start` raises `Configuration::BootError`, with nothing bound, when:

* the listener's address is public, or `0.0.0.0`;
* it is not loopback and there is no certificate;
* the deployment has no `url`;
* nobody is set to decide, or the list of people has a gap: nobody who asks, nobody who approves (unless it is a list
  [without approval](#without-approval)), a person nobody else can approve, one key under two names, or `require_touch` with a key that is
  not a hardware key;
* `without_approval` is on and the list has an approver;
* an entry of a list in the environment cannot be read, `REMOTE_DASHBOARD_REQUIRE_TOUCH` is neither `true` nor `false`, both
  `REMOTE_DASHBOARD_PEOPLE` and `REMOTE_DASHBOARD_ASKERS` are set, or a list is set together with `REMOTE_DASHBOARD_ISSUER`;
* an OAuth server is set without its address or credentials;
* `REMOTE_DASHBOARD_EDIT` names something that cannot be changed from here, or is set together with an OAuth server;
* no `config.on_audit` callback is registered;
* the app runs in development, where `Handler::DevDashboard` is the way.

## People and their keys

`config.remote_dashboard.signed { |people| ... }` (`SignedApprovals`) lists people by the lines of their `.pub` files. The app checks
every signature itself: it asks no server and runs no program.

| Call | What it does |
| --- | --- |
| `asker(name, key)` | This person may ask. Call it again for a second key |
| `approver(name, key)` | This person may approve what **others** ask |
| `without_approval = true` | The askers come in alone; the list may have no approver. Off by default |
| `require_touch = true` | The key that decides (an approver's, or without approval the person's) must be on a hardware token and be touched each time. Off by default |
| `max_minutes = 240` | The longest a visit may be |
| `revoked { \|id\| ... }` | Whether an approval was taken back, for an app that keeps that where every instance sees it. Its answer is believed for 15 seconds; when it raises, nobody is let in |

Keys are `ssh-ed25519` or `sk-ssh-ed25519@openssh.com`. RSA and ECDSA keys and SSH certificates are refused.

### People in the environment

An app that others install cannot have the names of one team in its code. It takes them from the environment:

| Variable | Holds |
| --- | --- |
| `REMOTE_DASHBOARD_PEOPLE` | Who may look. Alone without the next variable; with it, after an approval |
| `REMOTE_DASHBOARD_APPROVERS` | Who may approve what others ask |
| `REMOTE_DASHBOARD_ASKERS` | Who may ask, in place of `REMOTE_DASHBOARD_PEOPLE`. It does not turn the dashboard on, and without approvers the app does not start |
| `REMOTE_DASHBOARD_REQUIRE_TOUCH` | `true` for `require_touch`, else `false` or not set |

An entry is a name and the line of a `.pub` file. Entries are on lines of their own, or separated by `;`:

```bash
REMOTE_DASHBOARD_PEOPLE="ana ssh-ed25519 AAAA... ana@laptop; ben ssh-ed25519 AAAA..."
REMOTE_DASHBOARD_APPROVERS="sam sk-ssh-ed25519@openssh.com AAAA..."
```

The rules are those of a list in code. `signed { }` in the app's code replaces the lists and `REMOTE_DASHBOARD_REQUIRE_TOUCH`.

### Without approval

A person on the list signs an entry for themselves, and nobody else is asked. SSH to the machine and the listed key are what protects the
dashboard then. The entry counts when it is signed by a listed key, names this `url` and the key of the session, has a reason, is not
dated ahead, lasts no longer than `max_minutes` and is not over. Once an approver is on the list, no entry counts.

The audit log has the person as their own `approver`, which happens in no other case. At start the log `azu.dashboard` says that
people come in without an approval.

### What counts as an approval

An approval counts when all of this is true:

* it is signed by a listed approver, for the name and the key of a listed asker, and they are two people;
* it names this `url`, and is signed as a dashboard approval (each document has an SSH namespace of its own, so a signature made for Git is
  worthless);
* it was given within 4 hours of the question, is not dated ahead (30 seconds are allowed for the clocks), lasts no longer than
  `max_minutes` and is not over;
* the asker signed the key of the session with the key the approval names;
* it was not taken back.

An approval is good on every instance of the deployment, and for a new session after the client crashed, until its time ends.

### What it does not do

* The list is code, or the environment of the process. Whoever can deploy a changed list, or change those variables, can let themselves in.
* Without `require_touch`, a program that can use an approver's `ssh-agent` can approve. With it, the app believes the kind of key
  the public key says: list the key of an approver only after you have seen it made on the hardware token.
* Without approval, a program that can use a listed person's `ssh-agent` and reach the listener can look. `require_touch` is against that too.
* `azu approve --revoke` reaches one instance, which forgets it when it restarts. Give `revoked` for more.

## An OAuth server in place of signatures

`config.remote_dashboard.oauth(issuer, client_id, client_secret)`, or `REMOTE_DASHBOARD_ISSUER`, `REMOTE_DASHBOARD_CLIENT_ID` and
`REMOTE_DASHBOARD_CLIENT_SECRET`, lets an OAuth server decide, such as [Authority](https://azutoolkit.org/docs/authority/). It must have
an approval step, bind its tokens to a key (DPoP) and answer `/oauth/introspect`. The token must be active, name `url` in its
audience, have the scope `dashboard:observe` and belong to a person: one an agent uses is refused.

| | Signed | OAuth server |
| --- | --- | --- |
| Needs | SSH keys | A server, and this app's credentials there |
| Asking | A text you send yourself | A page and mail |
| Second factor | A hardware key (`require_touch`) | The server's |
| Changing people | A deploy | At once |
| Taking back | Per instance, at once | Everywhere, within 15 seconds |
| When the server is down | | Nobody is let in (`503`) |

For another system, inherit from `Azu::Dev::Remote::Approvals` (`kind`, `grant(token)`) and set `config.remote_dashboard.approvals`.

## Edit mode

With `REMOTE_DASHBOARD_EDIT`, a person can ask for changes after they came in with `azu connect --edit`. To set it up, see
[Change production from the dashboard](../../how-to/deployment/change-production.md).

| Name | Changes | Refused |
| --- | --- | --- |
| `tasks` | Runs a [task](../api/tasks.md) with `remote: true`, and the tasks it needs | Every other task |
| `flags` | Switches a [feature flag](../api/features.md) on or off for everyone, or back to its definition | A flag that `FEATURE_<NAME>` decides, and every flag while the store is `Store::Memory` |

Each change goes through these steps:

1. The page asks. The app answers with a document that says all of the change, and makes nothing.
2. The person reads the document in the terminal and signs it, to the letter, with the SSH key on the list.
3. The app checks the signature, writes `dashboard.change` to the audit log, makes the change, and writes `dashboard.change_result`.

The page cannot answer for the person: the client hands it no signature, and lets it send nothing but the question.

A signature is good when all of this is true:

* it is by a key of the person who asked, or, where [approvers are listed](#people-in-the-environment), by an approver who is somebody else;
  with `require_touch`, by a hardware key that was touched;
* it is over exactly the document the app keeps, which names the deployment, the instance, the session, the person and a random number, and
  is signed as a change (a namespace of its own);
* it comes within 2 minutes of the question, or 15 where an approver signs, and before the session ends;
* the change was not made, taken back or replaced by another question of the session;
* no other change is going on in this process.

A change that the app is too busy to begin within 5 seconds is given up, and does not happen later.

An entry or an approval for edit mode names the scope `dashboard:observe dashboard:edit` and lasts 30 minutes at most. One person is in edit
mode on an instance at a time. When the audit callback raises or takes more than 5 seconds, the change is not made (`503 audit_failed`).

A program that can use a listed person's `ssh-agent` can sign for them here too. `require_touch` is against that.

## Requests

| Request | Answer |
| --- | --- |
| `GET /.well-known/azu-dashboard` | `{v, url, app, instance, path, time, approval, hints, edit}`, for everyone who reaches the listener. `v` is the version a client must speak: `2` where `approval` is `none`, else `1` |
| `POST /session` | Starts a session: `201` with `person`, `scopes`, `ends_at`, `instance`, `environment`; `409 busy`; `403 edit_off` |
| `DELETE /session` | Ends it: `204` |
| `POST /revocations` | Takes an approval back and ends its session: `204`. The body is what an approver signed; `403` otherwise |
| `GET /dev-dashboard`, `/errors.json`, `/errors/<id>[.json]`, `/traces.json`, `/traces/<id>[.json]`, `/catalog.json`, `/catalog/box[.json]?name=<box>`, `/mermaid.js` | The page and what belongs to it; `409 no_session` without a session |
| `POST /dev-dashboard/changes` | In edit mode: asks for a change, `{"kind": "tasks", "name", "arguments": ["email=..."]}` or `{"kind": "flags", "name", "to": "on"}`. `201` with `id`, `title` and the `document` to sign; `409 not_possible` |
| `GET`, `DELETE /dev-dashboard/changes/<id>` | How it goes: `state` (`waiting`, `running`, `done`, `failed`, `withdrawn`, `expired`), `message`, `output`. `DELETE` takes it back while it waits |
| `POST /dev-dashboard/changes/<id>/signature` | Makes it; the body is the signature in base64url. `403 not_signed`, `409 over`, `409 busy`, `503 audit_failed` |

Everything else is `404`. All but the first and the revocation need `Authorization: DPoP <token>` and a `DPoP` proof (RFC 9449) by the
session's Ed25519 key, whose `htu` is `<url>/<instance><path>`: a proof works on one instance, for one request, within a minute. A
refusal is `401`.

Every answer has a content security policy that names the dashboard's own scripts by their hashes: nothing that a visitor of the app sent
could run in the page, or leave it.

## What is shown

The bar on top names the environment, the app, the instance, the person and the time left.

* **Left out** (in edit mode, the tasks and flags that may be changed are there): the CQL Runner, the REST client, the SQL editor and the rows of tables, clearing metrics, running tasks, switching flags, showing or
  saving settings, mail previews and the bodies of mail, and the environment variables, directory and process on an error's page.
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

Headers, cookies, parameters and bodies are never kept. The one exception is `X-Request-ID`: with the remote dashboard on, the app
takes a visitor's only when it looks like an id (64 letters, digits, `.`, `_`, `:` or `-`), and makes its own otherwise.

{% hint style="warning" %}
A message of an exception or a job is free text. Azu takes out what looks like a value (quotes, addresses, tokens, long numbers), but it
cannot know every secret a program may write into a sentence. Treat the page as internal.
{% endhint %}

## Audit

`config.on_audit` gets `dashboard.session_start` and `dashboard.session_end`, with the person as principal, the session's id as
`request_id` and, in `details`, what is known of the approval: `approver`, `reason`, `ticket`, the fingerprints of both keys and the
`approval`'s id. The end has the reason in `error_code`: `left`, `expired`, `idle`, `revoked`, `replaced`, `disabled` or `stopped`. When the
callback raises on the start, or takes more than 5 seconds, the session does not start (`503 audit_failed`). The same lines go to the log `azu.dashboard`.

A change in edit mode adds two: `dashboard.change` before it is made, with the outcome `Pending`, and `dashboard.change_result` with
`Succeeded` or `Failed` (the class of the error in `error_code`). Their `details` also have `change` (an id), `kind`, `what` (the task and its
arguments, or the flag and what it was switched to), `signed_by` and `signed_key`. What a task printed is in neither. A `Pending` without a
result has one of two causes: the process ended in the middle of the change, or the callback took more than 5 seconds to write `Pending`, and
then the change was not made.

## Cost

While it is off: none. While it is on and nobody looking: the monitor is a comparison per request, and an error or a job is
cleaned and stored. During a session each request is timed and traced. Pages are drawn on a thread of their own, one at a time, so
the requests of the app do not wait for them.

## Limits

* A session shows one instance. Behind a load balancer, connect to an instance, not to the balancer.
* Nothing from before the session but errors and jobs, and those only since the process started.
