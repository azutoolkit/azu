# Inspect production from your machine

See the dev dashboard of a deployed app in your own browser. It is read-only until you [turn on more](change-production.md), and comes through a private listener that only people
with SSH (or another private way) to the machine reach. [Remote dashboard](../../reference/dev/remote-dashboard.md) has every setting
and rule.

You need an Ed25519 SSH key (`ssh-keygen -t ed25519`), SSH to the machine, and the [Azu CLI](https://azutoolkit.org/docs/cli/), 0.14.0 or later.

## 1. Record who looks

Once, in the app's code. The app refuses to start the dashboard without an audit callback; when the callback raises, nobody is let in.

```crystal
require "azu"
require "azu/dev/remote"

module MyApp
  include Azu

  configure do |config|
    config.on_audit do |event|
      # write it where your other audit records go
      Log.for("audit").info &.emit(event.action || "request", person: event.principal.try(&.id), details: event.details.to_s)
    end
  end
end
```

Nothing listens yet, and nothing is collected.

## 2. List who may look

```bash
azu connect deploy@app-1.example.com
```

The app has no dashboard yet, so this prints your line for its environment. Set it, name the deployment, and restart the app:

```bash
REMOTE_DASHBOARD_PEOPLE="ana ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIlizSIN3DQV78VPNjVvvwjgf+P5HqbPYCYu3BOMdjAE"
REMOTE_DASHBOARD_URL=https://ledger-production.example.com
```

A public key is no secret. Separate several people with `;`. Use another `REMOTE_DASHBOARD_URL` in staging, and never the same in both.

{% hint style="danger" %}
Whoever can change these variables can let themselves in. So can whoever has SSH to the machine and a key on the list: nobody else is
asked. To have a second person agree to each visit, [name an approver](#ask-a-second-person).
{% endhint %}

## 3. Look

```bash
azu connect deploy@app-1.example.com
```

It asks why you want to look, signs with your SSH key and opens the browser. The app writes down who looks and why before it shows
anything. Ctrl-C ends the visit, and so does its time: an hour, or what you say with `--minutes`.

`azu connect` remembers the app. Later its name is enough, and without one it lets you pick.

## Leave the port closed to others

The listener is on `127.0.0.1:7070`. Do not publish it in the container, and do not route it through a load balancer or a proxy. An SSH
tunnel, which `azu connect` opens itself, and `kubectl port-forward pod/ledger-7d9 7070` both keep it on loopback (with the latter:
`azu connect --url http://127.0.0.1:7070`). On a private address (`REMOTE_DASHBOARD_HOST=10.0.0.5`) it needs a certificate; a public
address is refused at boot.

On the machine itself, this names the deployment and the instance. Everything else answers `401` without a listed key:

```bash
curl http://127.0.0.1:7070/.well-known/azu-dashboard
```

## Ask a second person

Name who may approve, best with a hardware key (`ssh-keygen -t ed25519-sk`), and restart:

```bash
REMOTE_DASHBOARD_APPROVERS="sam sk-ssh-ed25519@openssh.com AAAA..."
```

From now on nobody comes in alone, and nobody can approve their own visit. `azu connect` prints a request to send, for example in chat.
The approver copies it, runs `azu approve`, reads who wants to see what and for how long, signs, and sends the answer back. Copied and
confirmed in the waiting command, it opens the dashboard. Neither text is a secret: without the asker's SSH key the approval opens
nothing.

`azu approve --setup` prints an approver's line.

An app that is yours alone can have both lists in its code, where a change to them is reviewed (`CODEOWNERS`, or a policy of your review
tool). The process then needs `REMOTE_DASHBOARD_ENABLED=true`:

```crystal
require "azu"
require "azu/dev/remote"

module MyApp
  include Azu

  configure do |config|
    config.remote_dashboard.signed do |people|
      people.asker "ana", "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIlizSIN3DQV78VPNjVvvwjgf+P5HqbPYCYu3BOMdjAE ana@laptop"
      people.approver "sam", "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIJsaDYXQYruc6bilCYDIK4YSOeG+zmrRO2M9t03//7LHAAAABHNzaDo= sam"
      people.require_touch = true # approvers use hardware keys
    end
  end
end
```

To approve on a web page, with mail and two-factor authentication, use an
[OAuth server](../../reference/dev/remote-dashboard.md#an-oauth-server-in-place-of-signatures) such as Authority.

## End it early

* `config.remote_dashboard.disable` in the running process, or a start with `REMOTE_DASHBOARD_ENABLED=false`, closes the door for everyone.
* A person who leaves the list is out with the next start.
* `azu approve --revoke` takes an approval back on the instance it is sent to.
