---
description: "How Azu Sim runs a whole app inside seeded, single-threaded universes, what it virtualizes, and where its limits are."
---

# Deterministic simulation

Web applications rarely fail inside one function. They fail between two requests that overlap, between
a transaction and the job it enqueued, between a retry and the first attempt that did go through.
Those failures depend on timing, so a spec that passes once says little, and a bug that shows up in
production cannot be made to show up again.

Azu Sim removes the timing. An app compiled with `-Dazu_sim` runs inside a **universe**: one seed
decides what time it is, every random value, and the order in which fibers run. The same seed gives
the same universe every time, down to the SQL statement. A failure is then a number, and the number
is the bug report.

## What one seed decides

| Source of chance | In a universe |
|---|---|
| Wall clock and monotonic clock (`Time.utc`, `Time.instant`, `Azu::Clock`) | A virtual clock that starts on 2026-01-01 and moves only when every task is waiting |
| `sleep`, `select ... when timeout(...)` | Timers of the virtual clock: thirty days pass in the time it takes to sort them |
| `Random::Secure`, `UUID.random`, `rand`, `shuffle`, `sample` | Seeded generators: ids, tokens and jitter repeat. A fiber started outside the universe (a cache's cleanup loop) keeps real randomness, so its draws, at moments only real time decides, take nothing from the universe's |
| Which fiber runs next | The simulator: one task runs at a time and the seed picks the next one at each scheduling point |
| The network between a client and the app | A simulated hop with a latency, which can lose, delay or duplicate a request |
| The database | A SQLite file emptied before each universe, where each statement takes a little virtual time |
| The job worker | The simulator: each job is a task, retried on virtual time |

The first four are done by reopening the Crystal standard library, underneath every shard. CQL, JoobQ,
the session shard and your own code read `Time.utc` and call `sleep` as they always do; in a universe
those calls reach the simulator. Nothing in your app changes, and nothing in a production build
changes either: `require "azu/sim"` refuses to compile without the flag, so the reopenings are never
in a binary that serves.

## Scheduling points

A task runs until it waits: for time (`sleep`), for a request to cross the simulated network, for a
SQL statement, for a job, or at an explicit `Azu::Sim.point("name")`. There the simulator takes over.
Waiting takes **virtual time**: a statement takes between 50 microseconds and 2 milliseconds, a network
hop between 1 and 50, both drawn from the seed. That is what makes two requests overlap in one
universe and run one after the other in the next.

When no task can run, the clock jumps to the next timer. When there is no timer either and the
scenario has not finished, the universe is reported as a deadlock.

## What is checked

After every step the simulator runs your **invariants**: statements about the whole system that must
never be false, such as "the ledger sums to what it was opened with". After the scenario it runs the
**eventual** checks: statements that must become true in time, such as "every job has ended". Three
checks are built in: no response of 500 or more unless an injected fault explains it, no exception
escaping a task, and no deadlock.

A failing universe is run a second time before it is reported. If the two timelines differ, the
report says `NONDETERMINISM` and names the first event where they part: the simulator does not hand
out a seed it cannot reproduce.

## Faults

Faults are drawn from their own random stream, so switching one on does not change the ids the app
generates. They are the ordinary accidents of production:

* `network`: a request or its response is lost, and the client times out
* `duplicate`: a request or a job is delivered twice
* `db-deadlock`: a statement inside a transaction fails as a deadlock victim
* `db-disconnect`: a statement fails because its connection was lost
* `clock-skew`: the wall clock steps forwards or backwards while the monotonic clock keeps going
* `job-crash`: a worker dies before a job or after running it, so the job runs again

## From production back to a universe

The [Flight Recorder](../reference/api/flight-recorder.md) keeps the last requests and job triggers of
a running app, scrubbed of credentials. When a request ends in an unhandled exception it writes them
out as a Replay Bundle. The simulation binary replays a bundle with the recorded timing, or in
hundreds of universes that move each input a little and inject faults, until one of them fails the
way production did.

A bundle holds inputs and their timing, not state. It replays against the data your simulation seeds,
and its requests carry no cookies or tokens: you tell the replay which seeded user a recorded request
belongs to.

## Limits

{% hint style="warning" %}
A universe is exact for what the simulator owns. Know what it does not own before you trust a green run.
{% endhint %}

* **SQLite is not PostgreSQL.** `azu/sim/sqlite` is snapshot isolation with one writer: a transaction
  that read rows another transaction has changed since fails when it writes, where PostgreSQL's default
  READ COMMITTED would let it overwrite them. `azu/sim/postgres` runs the real server instead, at the
  cost of speed: tens of universes a second where SQLite gives hundreds. In both, `CURRENT_TIMESTAMP`
  and `now()` inside SQL read the real clock: bind `Time.utc` instead.
* **Redis is not simulated.** Cache, throttle, presence, feature flags and pub/sub run on their memory
  stores. JoobQ's Throttle, Retry and Timeout middlewares, which talk to Redis, are left out; retries
  follow the job's `retries`.
* **Real I/O is waited for, not simulated.** While a task reads a socket or a pipe or waits for a
  subprocess, the universe stands still, so the answer is deterministic only if the outside is: a
  database emptied before each universe, a subprocess given the same files and dates. Call services on
  the network through a fake. A thread is outside the universe altogether.
* **A seed belongs to a binary.** Change the code or the scenario and the same seed is a different
  universe. Replaying a seed after a fix shows that this timeline is gone, so run fresh seeds too.
* **The reopenings follow the standard library.** They are written against Crystal 1.22 and pinned by
  specs that CI also runs on the latest Crystal.

## See also

* [Simulate your app](../how-to/testing/simulate-your-app.md): a walk through a race, from the seed to the fix
* [Simulation reference](../reference/api/sim.md): the API, the command line and the MCP tools
* [Flight Recorder](../reference/api/flight-recorder.md)
