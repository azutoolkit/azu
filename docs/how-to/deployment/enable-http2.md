---
description: Serve an Azu application over HTTP/2 on its TLS port.
---

# Enable HTTP/2

Azu serves HTTP/1.1 by default. HTTP/2 is opt-in: it is one more shard and one `require`, and it changes nothing for
clients that do not ask for it.

## Add the shard

```yaml
dependencies:
  http2:
    github: azutoolkit/http2
    version: ~> 0.1.0
```

```bash
shards install
```

## Require it

<!-- prelude -->
```crystal
require "azu"
require "azu/http2"
```

## Configure TLS

HTTP/2 is negotiated during the TLS handshake (ALPN), so the application needs a certificate:

```bash
SSL_CERT=/etc/ssl/app/fullchain.pem
SSL_KEY=/etc/ssl/app/privkey.pem
```

On that port, a client that offers `h2` is served over HTTP/2 and any other client over HTTP/1.1. Every request goes
through the same handlers, router and endpoints: `request.version` is `HTTP/2.0`, the `:authority` of the request is
its `Host` header, and response header names are sent in lower case.

Check it:

```bash
curl -sI --http2 https://localhost:4000/ | head -1
```

```
HTTP/2 200
```

Without a certificate the application starts and speaks HTTP/1.1 only; the log says so once.

## Behind a reverse proxy

A proxy that terminates TLS usually speaks HTTP/1.1 to the application, and nothing has to be enabled. If yours speaks
HTTP/2 without TLS to its backends ("h2c", prior knowledge), allow it:

```bash
HTTP2_CLEARTEXT=true
```

Leave it off on a port that is reachable from outside the proxy.

## Limits

An HTTP/2 connection carries many requests, so it has limits of its own, in `config.http2`. The defaults are safe for
a public server:

```crystal
module MyApp
  include Azu

  configure do |config|
    config.http2.max_concurrent_streams = 100  # requests at once on one connection (HTTP2_MAX_CONCURRENT_STREAMS)
    config.http2.max_header_list_size = 16_384 # bytes of request headers
    config.http2.idle_timeout = 60.seconds     # a connection with no request in flight
    config.http2.stall_timeout = 30.seconds    # a client that stops reading a response, or goes silent mid-request
    config.http2.drain_timeout = 30.seconds    # requests in flight when the server shuts down
  end
end
```

`SERVER_MAX_CONNECTIONS` counts HTTP/2 connections too. The other `SERVER_*` timeouts describe one HTTP/1 request on
a connection and do not apply to HTTP/2 connections, which use the timeouts above.

A client that floods a connection (requests cancelled as soon as they are opened, endless header blocks, pings,
settings, empty frames) is disconnected; `reset_burst`, `reset_rate`, `control_burst` and `control_rate` set how much
is tolerated.

To keep a build that requires `azu/http2` on HTTP/1.1, set `HTTP2_ENABLED=false`.

## What stays on HTTP/1.1

WebSockets (channels and Spark live views) are opened by browsers on a connection of their own, over HTTP/1.1; they
work unchanged next to HTTP/2.

## Shutdown

On SIGTERM, HTTP/2 clients are told to open their next requests elsewhere (GOAWAY) and the requests in flight are
served, as described in [Shut down gracefully](graceful-shutdown.md).
