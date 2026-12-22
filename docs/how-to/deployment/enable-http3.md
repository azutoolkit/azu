---
description: Serve an Azu application over HTTP/3 (QUIC), beside HTTP/1.1 and HTTP/2. Experimental.
---

# Enable HTTP/3

{% hint style="warning" %}
HTTP/3 support is **experimental**. It is off by default, and off again with one variable. The QUIC transport
underneath is written in Crystal and has not seen production traffic yet: put it in front of real users only behind
a way to turn it off.
{% endhint %}

HTTP/3 runs over QUIC, on UDP. It is opt-in: one more shard, one `require` and one switch. Clients that do not use
it see no difference.

## Requirements

* TLS: a certificate and its key (`SSL_CERT`, `SSL_KEY`).
* A program linked to **OpenSSL 3.5 or newer**: QUIC's handshake needs it. With an older one the application refuses
  to start while HTTP/3 is on, and says why.
* The UDP port open in the firewall and the load balancer, next to the TCP port.

## Add the shard

```yaml
dependencies:
  http3:
    github: azutoolkit/http3
    version: ~> 0.1.0
```

```bash
shards install
```

## Require it and turn it on

<!-- prelude -->
```crystal
require "azu"
require "azu/http3"
```

```bash
HTTP3_ENABLED=true
SSL_CERT=/etc/ssl/app/fullchain.pem
SSL_KEY=/etc/ssl/app/privkey.pem
```

The application then also listens on UDP, on the port of its TLS listener. Every request goes through the same
handlers, router and endpoints: `request.version` is `HTTP/3.0`, the `:authority` of the request is its `Host`
header, and response header names are sent in lower case.

Check it with a curl built with HTTP/3:

```bash
curl -sI --http3-only https://localhost:4000/ | head -1
```

```
HTTP/3 200
```

## How clients find it

A browser first connects over TCP. Responses over HTTP/1.1 and HTTP/2 carry an `Alt-Svc` header that names the
HTTP/3 port, and the browser uses HTTP/3 for its next connections:

```
Alt-Svc: h3=":4000"; ma=86400
```

Behind a port mapping, say which port clients must use:

```bash
HTTP3_ADVERTISED_PORT=443
```

`require "azu/http2"` as well ([Enable HTTP/2](enable-http2.md)): a client that cannot reach the UDP port then
falls back to HTTP/2 instead of HTTP/1.1.

## Settings

```crystal
module MyApp
  include Azu

  configure do |config|
    config.http3.enabled = true                  # HTTP3_ENABLED
    config.http3.port = 4000                     # the UDP port, when it is not the TCP port (HTTP3_PORT)
    config.http3.max_connections = 10_000        # QUIC connections at once (HTTP3_MAX_CONNECTIONS)
    config.http3.max_field_section_size = 16_384 # bytes of request headers
    config.http3.header_timeout = 10.seconds     # time a client has to send the headers of a request
    config.http3.quic.max_streams_bidi = 100_u64 # requests at once on one connection
    config.http3.quic.max_idle_timeout = 30.seconds
    config.http3.retry = :under_load             # when clients must prove their address first: :never, :always
  end
end
```

The `SERVER_*` limits describe TCP connections and HTTP/1 requests; they do not apply to HTTP/3, which uses the
settings above.

A client that floods a connection (frames and streams that carry no request, malformed requests, requests cancelled
as soon as they are sent) is disconnected; `control_burst` and `control_rate` set how much is tolerated.

## Several instances

A QUIC connection belongs to the instance that accepted it. Give every instance behind one address the same secret:

```bash
HTTP3_SECRET=$(openssl rand -hex 32)
```

A client whose packets reach another instance, or an instance that restarted, is then told at once that its
connection is gone, and opens a new one. The load balancer must send the UDP packets of one client address to one
instance.

## What is not there

* Connection migration: a client whose address changes opens a new connection.
* 0-RTT (requests sent with the first packet of a resumed connection): never accepted, as they can be replayed.
* QPACK's dynamic table: headers are compressed with the static table and Huffman coding only.
* Server push, and WebSockets over HTTP/3: channels and Spark live views stay on HTTP/1.1, on a connection of
  their own.

## Shutdown

On SIGTERM, HTTP/3 clients are told to send their next requests elsewhere (GOAWAY), the requests in flight are
served, and the connections are closed, as described in [Shut down gracefully](graceful-shutdown.md).
