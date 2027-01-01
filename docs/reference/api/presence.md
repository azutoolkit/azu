---
description: "Track who is in a topic across processes with `Azu::Presence`, and receive join and leave diffs."
---

# Presence

`Azu::Presence` answers "who is in this topic right now?" across processes. A *key* (a user id, a session) is
tracked in a topic with some metadata; `list` returns the keys that are present, and every change is published
as a join/leave diff through [`Azu::PubSub`](pubsub.md) on `presence:<topic>`. It comes with `require "azu"`. It is
not an authorization layer: anyone who may subscribe to a topic sees every meta in it.

```crystal
require "azu"

meta = Azu::Presence.track("room:1", "alice", {name: "Alice", device: "phone"})
Azu::Presence.track("room:1", "alice", {name: "Alice", device: "laptop"})

Azu::Presence.list("room:1")                # => {"alice" => [two metas, oldest first]}
Azu::Presence.untrack("room:1", "alice", meta.ref) # removes the phone only; alice is still listed
Azu::Presence.untrack("room:1", "alice")           # removes what this node tracked for alice
```

## API

### Track, list, untrack

- `track(topic, key, meta = nil) : Meta` adds one `Meta` to the key. Several calls for the same key (several
  sockets, tabs or nodes) make one user with several metas.
- `Meta` has `ref` (unique across the cluster, `<node>.<counter>`), `node`, `key`, `data` (a `JSON::Any`) and
  `joined_at` (unix milliseconds).
- `untrack(topic, key, ref = nil)` removes the metas this node tracked for *key*, or only *ref*, and returns them.
  A node can only remove its own metas. When the store refuses the delete the error is raised and the next
  heartbeat finishes the removal and publishes the leave.
- `list(topic)` returns the live metas of every node, by key.

Limits keep a topic bounded: a key is at most 256 bytes, a meta at most `max_meta_bytes` of JSON (1024) and a
node tracks at most `max_entries` (10 000) metas. `Azu::Presence::LimitExceeded` is raised beyond them. A topic or key
that contains U+001F raises `ArgumentError`.

### Diffs

```crystal
require "azu"

subscription = Azu::Presence.subscribe("room:1") do |diff|
  diff.joins.each { |key, metas| puts "#{key} +#{metas.size}" }
  diff.leaves.each { |key, metas| puts "#{key} -#{metas.size}" }
  puts "arrived: #{diff.arrived}, departed: #{diff.departed}"
end
subscription.cancel
```

`joins` and `leaves` carry every meta added or removed, by key. `arrived` names the keys that were absent
before, `departed` those that are absent now: a user with two devices *departs* only when the last meta goes.
The wire format is the JSON of `Azu::Presence::Diff`.

### Channels

Include `Azu::Presence::Tracked` in a channel to tie presence to its socket. `track_presence` remembers what it
tracked and `teardown` untracks it, however the socket ends (close frame, dropped peer, a handler that raised).
A channel that does not include the module tracks nothing.

```crystal
require "azu"

class RoomChannel < Azu::Channel
  include Azu::Presence::Tracked

  def on_connect
    presence_updates("room:1") # diffs reach on_broadcast, which sends them to the socket
    track_presence("room:1", params["user"], {device: params["device"]?})
  end

  def on_message(message : String)
  end

  def on_binary(binary : Bytes)
  end

  def on_ping(message : String)
  end

  def on_pong(message : String)
  end

  def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
  end
end
```

Subscribe before tracking if the socket should see its own join. `presence_updates` also makes the node watch the
topic (see [Guarantees](#guarantees)).

### Backends

`Azu::Presence.default` is a `Tracker` over `Store::Memory` (one process). For several processes give every
node the same `Store::Redis` and use the Redis PubSub backend, so diffs cross nodes as well:

```crystal
require "azu"

Azu::PubSub.backend = Azu::PubSub::Redis.new
Azu::Presence.default = Azu::Presence::Tracker.new(Azu::Presence::Store::Redis.new, ttl: 30.seconds)
```

Both build their connections with [`Azu::Redis`](redis.md) and share one pool when they read the same URL; to choose
the pool yourself pass an `Azu::Redis::Client` instead of the URL (`Store::Redis.new(client)`). Without an argument
`Store::Redis` reads `PRESENCE_REDIS_URL`, then `PUBSUB_REDIS_URL`, then `REDIS_URL`; the backend reads
`PUBSUB_REDIS_URL`, then `REDIS_URL`.
[Real-time across processes](../../how-to/deployment/scale-horizontally.md#real-time-across-processes) sets both up
for several nodes.

`Store::Redis.new(url, prefix, server_time: true)` (prefix `"azu:presence:"` by default) keeps a topic in the hash
`<prefix>t:<topic>` (`ref` => meta JSON), an index per key in `<prefix>k:<topic>\u001f<key>` and the leases in
`<prefix>nodes`. Each write gives the topic and index hashes one day to live (`RETENTION`).

{% hint style="warning" %}
Environments that share a Redis need distinct prefixes.
{% endhint %}

`Tracker.new(store, node:, ttl:, heartbeat:, interval:, pub_sub:, max_meta_bytes:, max_entries:)`:

| Option | Default | Meaning |
| --- | --- | --- |
| `node` | random per boot | Node id; the prefix of every `ref`. Keep it unique per process. |
| `ttl` | 30 seconds | How long a lease lives without being renewed. |
| `heartbeat` / `interval` | on / `ttl / 3` | The fiber that renews the lease; `heartbeat: false` leaves `sweep` to you. |
| `pub_sub` | `Azu::PubSub.backend` | Where diffs are published. |
| `max_meta_bytes` | 1024 | Largest meta, as JSON. |
| `max_entries` | 10 000 | Most metas this node tracks. |

{% hint style="warning" %}
`unwatch(topic)` is deprecated: it drops every claim on the topic at once.
{% endhint %}

`watch(topic)` returns a `Watch` and `subscribe` a `Subscription`; both are counted per topic, and the node stops
following a topic (and drops its subscription and its remembered view) when the last of them is cancelled. A
`Tracked` channel gives its watches back in `teardown`.

`update(topic, key, ref, meta)` replaces a meta (it tracks the new one before it untracks the old one, so the key
neither departs nor arrives) and returns the new one, or nil when this node does not own *ref*. `shutdown` untracks everything this node tracked and stops the heartbeat; a later
`track` starts it again, and `Azu.shutdown` calls it for the default tracker.

A store is a Strategy: implement `Azu::Presence::Store` (`put`, `delete`, `stored`, `renew`, `leases`, `forget`,
`evict`, and optionally `shutdown`, `now`, `refs`, `refresh` and `present?`) and the shared expiry logic in `live` comes with it.

## Behavior

### Guarantees

- **Merging.** Each node owns the metas it tracked and is the only one to add or remove them, so a topic is the
  union of per-node sets that never overlap. Merging is commutative and idempotent and needs no coordination
  (a conflict-free replicated set per node, with a per-node monotonic counter in every `ref`).
- **Crashes.** Every node renews a lease every `ttl / 3` and re-asserts its metas then. When a lease is older
  than `ttl` (SIGKILL, power loss, partition), `list` stops returning the node's metas on every other node and
  the next sweep of a node that watches the topic (`subscribe` or `watch`) publishes the `leaves`; `list` itself
  publishes nothing. A node that was only paused (or whose Redis was restarted or flushed) re-asserts its metas on
  its next beat and the watching nodes publish their `joins` again, with the key `arrived`. Nodes that do not watch
  a topic publish nothing for it, so some node must subscribe for diffs to exist at all.
- **Redis outages.** A failed beat is logged at `warn` and retried at the next interval. When Redis stays away for
  longer than `ttl`, the other nodes treat this node as gone and publish its keys as `departed`, then as `arrived`
  again after its first beat that succeeds.
- **Reconnects.** When the `PubSub::Redis` subscriber connection drops, the listener reconnects with jittered
  exponential backoff (0.5 seconds, doubling up to 15). Diffs and broadcasts published in the meantime are lost.
- **Diffs are hints.** They are not queued: a subscriber that was disconnected misses them and the same leave
  can arrive from several nodes. Apply them by `ref`, and after a reconnect fetch the current state (`list`, or the
  page) instead of assuming every diff arrived. `arrived` and `departed` are decided by the node that made the
  change, so two nodes tracking the same new key at the same instant may both report `arrived`.
- **Clocks.** `Store::Redis` writes and judges leases with the Redis `TIME`, so nodes need no synchronized
  clocks. `Store::Memory` and `Store::Redis.new(..., server_time: false)` follow `Azu::Clock`: specs install
  `Azu::Clock::Fake`, advance it and call `sweep`.
- **Gaps.** Every diff carries `node` and a per-node `seq` (1, 2, 3...). A gap in the `seq` of one node means
  diffs were missed: call `list` again. A restarted node has a new id and starts at 1.
- **Access.** Every subscriber receives every meta of the topic, so keep secrets (emails, tokens) out of them.
  `track`, `list`, `subscribe` and `watch` have no authorization hook: check that the user may see a topic before
  passing a client-chosen one. Topics are limited to 256 bytes. `Channel#subscribe` and `Channel#broadcast` refuse
  topics starting with `presence:` (`PubSub::RESERVED_PREFIX`), so a client cannot forge a diff; code that calls
  `Azu::PubSub` directly is trusted.
- **Cost.** `list` and a sweep of a watched topic read the whole topic, so track users per room, not one global
  topic with millions of metas. `track` and `untrack` read only the small index of the key (`Store::Redis`
  keeps one hash per key), and a sweep writes only what the store lost, then extends the retention of the rest
  in at most 64 pipelined calls per topic.

## See also

- [Real-time across processes](../../how-to/deployment/scale-horizontally.md#real-time-across-processes)
- [Channel](channel.md)
- [PubSub](pubsub.md)
- [Redis](redis.md)
