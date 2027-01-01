---
description: "Azu::FlightRecorder: a ring buffer of scrubbed requests and job triggers that is written out as a Replay Bundle when a request fails."
---

# Flight Recorder

`Azu::FlightRecorder` keeps the last inputs of a running app in memory and writes them to a file when
a request ends in an unhandled exception. The file is a **Replay Bundle**: what came in, in what order,
how far apart. [Azu Sim](sim.md) replays it. It is opt-in: `require "azu/flight_recorder"`.

```crystal
require "azu"
require "azu/flight_recorder"

Azu::FlightRecorder.configure do |recorder|
  recorder.directory = "tmp/flight"
  recorder.capacity = 500
  recorder.principal = ->(context : HTTP::Server::Context) { context.request.headers["X-Tenant"]? }
end

handlers = [
  Azu::Handler::RequestId.new,
  Azu::FlightRecorder::Handler.new,
  Azu::Handler::Rescuer.new,
] of HTTP::Handler
```

Mount the handler after `Handler::RequestId`, so each input carries the request id, and before
`Handler::Rescuer`.

## What is recorded

For each request: the time, verb, target, headers, body, request id, status, and the `principal` when
you name one. Before anything is stored:

* A header, query parameter or body field whose name looks like a credential
  (`Azu::Env::SENSITIVE`: password, token, secret, key, cookie, session, authorization and others) has
  its value replaced by `[FILTERED]`. `scrub` adds your own name patterns.
* The `Cookie` header is replaced whole.
* A password inside a URL (`scheme://user:password@host`) is replaced.
* A body is kept only when it is JSON or a form and no larger than `max_body`. Anything else is
  recorded as absent, with the reason in `body_omitted`.

{% hint style="warning" %}
Scrubbing goes by name. A secret in a field called `note` is recorded. Name such fields in `scrub`,
and treat the bundle directory as you treat your logs.
{% endhint %}

## Options

| Option | Default | Meaning |
|---|---|---|
| `capacity` | `256` | Inputs kept; the oldest is dropped |
| `max_body` | `16384` | Largest body kept, in bytes |
| `directory` | `"tmp/flight"` | Where bundles are written (files are created with mode `0600`) |
| `keep` | `20` | Bundles kept in the directory |
| `min_interval` | `10.seconds` | At most one bundle of an exception per this span |
| `scrub` | `[]` | More name patterns to replace |
| `principal` | `nil` | Names the sender of a request. Never return a credential |
| `enabled?` | `true` | Off: nothing is recorded or written |

## When a bundle is written

* When `Handler::Rescuer` reports an unhandled exception. The bundle's `trigger` is the exception
  class and `request_id` the failing request.
* When you call `Azu::FlightRecorder.dump(reason, message = nil)`, for a failure the app detects itself,
  whatever `min_interval` says. It returns the path, or nil when nothing was recorded or the recorder is off.

```crystal
require "azu"
require "azu/flight_recorder"

path = Azu::FlightRecorder.dump("ledger out of balance")
```

## Jobs

`require "azu/flight_recorder/joobq"` adds `Azu::FlightRecorder::JobMiddleware`, which records each
job a worker starts: its class, queue and payload, scrubbed by field name.

<!-- skip -->
```crystal
require "azu/flight_recorder/joobq"

JoobQ.config.middlewares << Azu::FlightRecorder::JobMiddleware.new
```

## The bundle

```json
{
  "format": "azu.replay-bundle/1",
  "azu": "1.7.0",
  "recorded_at": "2026-12-20T10:15:02Z",
  "trigger": "DB::Error",
  "message": "deadlock detected",
  "request_id": "req_1766225702123_9f2c",
  "inputs": [
    {"kind": "http", "at": "2026-12-20T10:15:01Z", "offset_ms": 0, "request_id": "req_...", "method": "POST",
     "target": "/transfers", "headers": {"Content-Type": "application/json", "Cookie": "[FILTERED]"},
     "body": "{\"from\":1,\"to\":2,\"amount\":50}", "principal": "acme", "status": 200}
  ]
}
```

A bundle holds inputs, not state: it replays against the data the simulation seeds, and its requests
have no credentials. [Replay a production failure](../../how-to/testing/simulate-your-app.md#replay-a-production-failure)
shows how to give them an identity.

## See also

* [Simulation](sim.md)
* [Deterministic simulation](../../explanation/simulation.md)
