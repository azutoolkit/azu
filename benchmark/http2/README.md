# HTTP/2 benchmark

Measures Azu on the [http2 shard](https://github.com/azutoolkit/http2) next to Axum and Actix Web, and the shard itself
next to h2o, hyper and Go's `net/http`. It is a suite of its own because it asks another question than
[`benchmark/`](../README.md): how much CPU time a server needs for a request over HTTP/2, with one client connection
carrying many requests. The numbers are in [`benchmark/snapshots/`](../snapshots/), in the files with `http2` in the name.

```sh
benchmark/http2/build.sh             # all servers, or: build.sh azu http2 axum
benchmark/http2/run.py               # every set, 5 runs each: about 15 minutes, writes results/<date>.json
benchmark/http2/run.py --set frameworks --cases small-20,upload --runs 3
benchmark/http2/run.py --report benchmark/http2/results/<date>.json     # as Markdown
```

It needs Linux with four CPUs, Python 3, `h2load` (nghttp2), `taskset`, `openssl`, and the compilers `build.sh` names.

## What is measured

Every server answers the same routes with the same status and body: `/` (`Hello, World!`), `/headers` (`ok` and 30
headers), `/bytes?n=` (n bytes, written in pieces of 64 KB) and `/upload` (reads the body, answers with nothing). TLS is
1.3 with AES-128-GCM everywhere: nothing pins it, but it is what h2load and all of these servers agree on.

| Set | Servers | Load |
|---|---|---|
| `servers` | the shard, h2o, hyper, Go | every load, one CPU |
| `frameworks` | the shard, Azu, Azu with `Rescuer` only, Azu with the request logger, Axum, Actix Web | every load, one CPU |
| `one-core`, `two-cores` | the shard, Azu, Azu with `Rescuer` only, Axum, Actix Web | 40 connections, with one and with two threads |
| `two-processes` | Azu, Azu with `Rescuer` only | 40 connections, two processes on one port |

The figure to compare is **CPU time per request or MB**, shown as a percentage of the bare shard's in the same row (100).
Requests per second are recorded too, but h2load comes close to its own limit against the fastest servers, and then they
say more about h2load. Each run starts a new server and warms it up; the servers take turns.

## Known differences

- **Headers.** Azu's default stack sends seven headers the others don't (eight over TLS). Rust and Go send a `date`, h2o
  a `server` header, the shard neither.
- **Middleware.** Azu's default stack without the request logger is compared with frameworks that have no middleware
  here. `azu-min` is the closer match.
- **Crypto.** The Crystal servers and h2o use OpenSSL, the Rust ones rustls, Go its own.
- **Nagle.** Axum's server for TLS leaves `TCP_NODELAY` off by default, which made its TLS downloads half as fast; it is
  turned on here, as in the others.
- **h2 version.** Actix Web 4 uses the 0.3 line of the `h2` crate, hyper and Axum the 0.4 line.
- **Threads.** Two threads are `SERVER_THREADS=2` for Azu, `WORKERS=2` for the Rust servers and h2o, `GOMAXPROCS=2` for
  Go, `CRYSTAL_WORKERS=2` for the shard.
- **Noise.** Downloads in cleartext are nearly all kernel work and vary by more than half between runs of one server.
  Don't rank by them. The percentages also move with the shard's own runs. On a shared virtual machine, read small differences as nothing.
