# Inspect production from your machine

See the dev dashboard of a deployed app in your own browser, after an approver let you in. The dashboard is read-only and comes
through a private listener. [Remote dashboard](../../reference/dev/remote-dashboard.md) has every setting and rule.

You need:

* an OAuth server that issues DPoP-bound tokens for the scope `dashboard:observe` and has an approval step, such as
  [Authority](https://azutoolkit.org/docs/authority/);
* a way to reach the machine that is not public: SSH, a VPN, or `kubectl port-forward`;
* a client that signs each request, as `azu connect --dashboard` does.

## 1. Load the module

Add the `authly` shard, which checks the proofs, and require both:

<!-- skip -->
```crystal
require "azu"
require "authly"
require "azu/dev/remote"
```

## 2. Record who looks

The app refuses to start without an audit callback. When the callback raises, nobody is let in.

```crystal
module MyApp
  include Azu

  configure do |config|
    config.on_audit do |event|
      # write it where your other audit records go
      Log.for("audit").info &.emit(event.action || "request", person: event.principal.try(&.id), reason: event.error_code)
    end
  end
end
```

## 3. Give the process its settings

```bash
REMOTE_DASHBOARD_ENABLED=true
REMOTE_DASHBOARD_URL=https://ledger-production.example.com
REMOTE_DASHBOARD_AUTHORITY=https://auth.example.com
REMOTE_DASHBOARD_CLIENT_ID=ledger-production
REMOTE_DASHBOARD_CLIENT_SECRET=...   # from your secret store
```

Use another `REMOTE_DASHBOARD_URL` in staging: a token that was approved for staging must not open production.

## 4. Leave the port closed to others

The listener is on `127.0.0.1:7070`. Do not publish it in the container, and do not route it through a load balancer or a proxy.
With `kubectl port-forward pod/ledger-7d9 7070` or an SSH tunnel it stays on loopback. On a private address
(`REMOTE_DASHBOARD_HOST=10.0.0.5`) it needs a certificate; a public address is refused at boot.

## 5. Check that it is there

On the machine itself:

```bash
curl http://127.0.0.1:7070/.well-known/azu-dashboard
```

It names the deployment and the instance. Anything else answers `401` without an approved token.

## Turn it off

Take the approval back at the OAuth server: the page stops within 15 seconds. To close the door for everyone, start the process
without `REMOTE_DASHBOARD_ENABLED`, or call `config.remote_dashboard.disable` in the running one.
