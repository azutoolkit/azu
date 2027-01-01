# Inspect production from your machine

See the dev dashboard of a deployed app in your own browser, after somebody else approved it. The dashboard is read-only and comes
through a private listener. [Remote dashboard](../../reference/dev/remote-dashboard.md) has every setting and rule.

You need:

* an Ed25519 SSH key for each person who asks and each who approves (`ssh-keygen -t ed25519`), best on a hardware key for approvers
  (`ssh-keygen -t ed25519-sk`);
* a way to reach the machine that is not public: SSH, a VPN, or `kubectl port-forward`;
* the [Azu CLI](https://azutoolkit.org/docs/cli/) with `azu connect --dashboard` and `azu approve`.

No other server takes part. To approve on a web page, with mail and two-factor authentication, use an
[OAuth server](../../reference/dev/remote-dashboard.md#an-oauth-server-in-place-of-signatures) such as Authority.

## 1. List the people, and record who looks

Paste the lines of their `.pub` files. The app refuses to start without an audit callback; when the callback raises, nobody is let in.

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

    config.on_audit do |event|
      # write it where your other audit records go
      Log.for("audit").info &.emit(event.action || "request", person: event.principal.try(&.id), details: event.details.to_s)
    end
  end
end
```

An app that others install leaves `signed` out and takes the people from the environment:
[People in the environment](../../reference/dev/remote-dashboard.md#people-in-the-environment).

{% hint style="danger" %}
Whoever can change this list and deploy it can let themselves in. Keep it in a file of its own and make a review of that file a rule
(`CODEOWNERS`, or a policy of your review tool).
{% endhint %}

## 2. Give the process its settings

```bash
REMOTE_DASHBOARD_ENABLED=true
REMOTE_DASHBOARD_URL=https://ledger-production.example.com
```

Use another `REMOTE_DASHBOARD_URL` in staging: an approval for staging must not open production.

## 3. Leave the port closed to others

The listener is on `127.0.0.1:7070`. Do not publish it in the container, and do not route it through a load balancer or a proxy.
With `kubectl port-forward pod/ledger-7d9 7070` or an SSH tunnel it stays on loopback. On a private address
(`REMOTE_DASHBOARD_HOST=10.0.0.5`) it needs a certificate; a public address is refused at boot.

## 4. Check that it is there

On the machine itself:

```bash
curl http://127.0.0.1:7070/.well-known/azu-dashboard
```

It names the deployment and the instance. Anything else answers `401` without an approval.

## 5. Ask, approve, look

Whoever wants to look runs this and sends the printed request to an approver, for example in chat:

```bash
azu connect --dashboard --ssh azu-production --reason "Checkout answers 500" --minutes 60
```

The approver runs `azu approve`, pastes the request, reads who wants to see what and for how long, signs, and sends the answer back.
Pasted into the waiting command, it opens the dashboard. Neither text is a secret: without the asker's SSH key the approval opens
nothing.

## End it early

* `azu approve --revoke` takes an approval back on the instance it is sent to.
* `config.remote_dashboard.disable` in the running process, or a start without `REMOTE_DASHBOARD_ENABLED`, closes the door for everyone.
* A person who leaves the list is out with the next deploy.
