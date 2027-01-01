---
description: "Azu::Sim: scenarios, invariants, faults, the simulated client, database and job worker, the command line and the MCP tools of a simulation binary."
---

# Simulation

`Azu::Sim` runs an app inside seeded universes. It is opt-in and needs its own build:
`require "azu/sim"` compiles only with `-Dazu_sim`, in a program separate from the app's server
(`App#start` raises in such a build). [Deterministic simulation](../../explanation/simulation.md)
explains the model; [Simulate your app](../../how-to/testing/simulate-your-app.md) is a walk-through.

| Require | Gives |
|---|---|
| `azu/sim` | The simulator, the simulated network, the command line, the MCP tools, bundle replay |
| `azu/sim/sqlite` | `Azu::Sim::SQLite`: the simulated database (needs the `sqlite3` shard) |
| `azu/sim/postgres` | `Azu::Sim::Postgres`: a real PostgreSQL in the universe (needs the `pg` shard) |
| `azu/sim/joobq` | `Azu::Sim::Jobs`: the simulator as JoobQ's worker (needs the `joobq` shard) |

## Defining a simulation

| Call | Meaning |
|---|---|
| `Azu::Sim.setup { \|sim\| ... }` | Runs at the start of every universe, without interleaving. Seed data here |
| `Azu::Sim.scenario(name) { \|sim\| ... }` | A flow to run in every universe. Several scenarios are separate universes |
| `Azu::Sim.invariant(name) { ... }` | Must hold after every step. The block answers `false`, or a sentence saying what is wrong, or raises, when it does not |
| `Azu::Sim.eventually(name, within: 1.hour) { ... }` | Must become true within that much virtual time after the scenario has finished |
| `Azu::Sim.replay_client { \|sim, input\| client }` | The client that sends a recorded request of a Replay Bundle |
| `Azu::Sim.allow_server_errors = true` | Do not fail a universe on a response of 500 or more |
| `Azu::Sim.point(name)` | A scheduling point in the code under test; does nothing outside a universe |
| `Azu::Sim.main` | Parses `ARGV`, runs and exits |

Invariants run in the simulator, between steps, and read committed data only.

### The scenario context

The block of `setup` and `scenario` is given an `Azu::Sim::Context`:

| Method | Meaning |
|---|---|
| `client(app = Azu::App.default, handlers)` | An `Azu::Sim::Client`: a [`Testing::Client`](testing.md) on the simulated network |
| `clients(count, app) { \|client, index\| ... }` | That many clients; the block prepares each |
| `concurrently(items, times: 1) { \|item, turn\| ... }` | One task per item, each running the block `times` times; waits for all. A request the network lost ends that turn |
| `concurrently(count) { \|index\| ... }` | The same for a number of tasks |
| `advance(span)` | Lets virtual time pass; timers, scheduled jobs and expiries inside it happen in order |
| `rand(range)`, `rand`, `pick(items)`, `chance(probability)` | Choices drawn from the seed |
| `point(name)` | A named scheduling point |
| `note(text)` | A line in the timeline |

`Azu::Sim::Client` adds a latency to each request, records `http.request` and `http.response`, and
raises `Azu::Sim::NetworkError` when the `network` fault loses the request or its answer (after a
30 second timeout of virtual time).

## Faults

| Name | What happens |
|---|---|
| `network` | A request or its response is lost |
| `duplicate` | A request or a job is delivered twice |
| `db-deadlock` | A statement inside a transaction raises `Azu::Sim::SQLite::Deadlock` (with `azu/sim/postgres`: any statement but those that control a transaction raises a `PQ::PQError` with SQLSTATE `40P01`, before it is sent) |
| `db-disconnect` | A statement raises `DB::ConnectionLost`; with `azu/sim/postgres` the connection is closed for real, so the server releases what its session held (advisory locks included) |
| `clock-skew` | The wall clock steps by up to five seconds either way; the monotonic clock does not |
| `job-crash` | A worker dies before a job, or after running it and before acknowledging it; the job runs again after `Azu::Sim::Jobs.visibility_timeout` (30 seconds) |

Each enabled fault happens with the chance of `--fault-rate` (0.05) at each place it can; `clock-skew` with
a tenth of it after each step. A response of
500 or more in a request that was hit by a fault is not reported as a failure.

## The simulated database

`Azu::Sim::SQLite.url` is the connection URL of a SQLite file in WAL mode (in `/dev/shm` where there
is one). Give it to your schema in the simulation build; every table is dropped before each universe,
so create the schema in `setup`.

* Each statement is a `sql` event with its bound values and takes 50 microseconds to 2 milliseconds of
  virtual time.
* A write that finds another task's transaction holding the write lock waits (`sql.lock_wait`) and
  fails after `Azu::Sim::SQLite.lock_timeout` (5 seconds).
* A transaction that read rows another transaction has changed since fails when it writes
  (`sql.conflict`).

## A real PostgreSQL

`require "azu/sim/postgres"` before the app, and set `Azu::Sim::Postgres.url` to its database. The
require selects CQL's crystal-db driver (`AZU_CQL_DRIVER=db`): the native engine reads from its
connections in fibers of its own, which would hold a universe up.

* Each statement is a `sql` event with its bound values and takes 50 microseconds to 2 milliseconds of
  virtual time. The round trip is a wait on the outside world (below), so statements reach the server one
  at a time, in the order the seed chose.
* Locks are the server's. A statement that waits for a lock another task holds is a `lock.wait` event;
  the other tasks go on, and the statement continues at `lock.granted`. The world tells such a wait from a
  slow statement by reading `pg_locks` on a connection of its own.
* A real deadlock is resolved by the server after its `deadlock_timeout` (one second of real time by
  default): the victim's statement raises SQLSTATE `40P01`.
* Empty the tables yourself before each universe, in `Azu::Sim.on_universe_start`.

## Waits on the outside world

A read from or a write to a socket or a pipe, `Socket#connect`, `Process#wait` and a blocking system call (`Fiber.syscall`,
which DNS lookups and `flock` go through) are external windows: while one is open no other task runs and
virtual time does not move; the simulator waits in real time. A subprocess
under a `select` timeout therefore sees none of its real duration. Mark anything else that blocks on the
outside with `Azu::Sim.external { ... }`.

`Azu::Sim.real_random { ... }` gives the block the machine's own randomness instead of the universe's, for work whose
amount depends on state kept between universes, such as opening a pooled connection. Only the calling fiber draws it.

* A universe replays as long as the outside answers the same for the same inputs. The nondeterminism
  check finds out when it does not.
* `World#external_limit` (60 seconds of real time) bounds one wait; past it the universe fails with
  `EXTERNAL_TIMEOUT`.
* The real time spent waiting is the report's `external_ms`. It is not part of the timeline.
* Asking the database which statements wait for a lock is itself a round trip, and tasks can run while it is
  out. When one did, the world looks again before it calls itself quiet, so a task woken in that moment is not
  reported as `DEADLOCK`.

## Jobs

With `azu/sim/joobq`, `JoobQ.enqueue`, `Job.enqueue` and `Job.delay` hand the job to the simulator,
which runs it as a task through the app's JoobQ middlewares. A failing job is retried with JoobQ's
backoff while it has `retries` left, then it is dead.

| Call | Meaning |
|---|---|
| `Azu::Sim::Jobs.entries` | Every job seen in this universe: `jid`, `queue`, `state`, `attempts`, `error` |
| `Azu::Sim::Jobs.pending`, `.completed`, `.dead` | By state |
| `Azu::Sim::Jobs.settled?` | Whether every job is completed or dead |

Queues are registered as in the app (`JoobQ.configure { queue ... }`).

## Command line

| Option | Meaning |
|---|---|
| `--seeds N` | Universes per scenario (100) |
| `--seed SEED` | First seed, decimal or `0x` hex; the others are derived from it. Default: random |
| `--replay SEED` | Run exactly this universe and print its timeline. Needs `--scenario` when there are several |
| `--scenario NAME` | Only this scenario |
| `--faults LIST` | Comma-separated faults |
| `--chaos` | Every fault |
| `--fault-rate RATE` | Chance of an enabled fault where it can happen (0.05) |
| `--replay-bundle FILE` | Replay a Flight Recorder bundle; with `--seeds`, in many universes around it |
| `--jitter MS` | With `--replay-bundle`: move each input by up to this much (50 with `--seeds`, else 0) |
| `--json` | One JSON document on stdout |
| `--trace-json` | With `--replay` or `--replay-bundle`: the document carries the whole timeline. Implies `--json` |
| `--keep-going` | Do not stop at the first failing seed |
| `--max-events N` | Fail a universe after this many events (2000000) |
| `--check-every N` | Check invariants after every Nth step (1) |
| `--log LEVEL` | Show the app's log, on stderr (off) |
| `--list` | Scenarios, invariants and faults |
| `--mcp` | Serve the MCP tools on stdin and stdout |
| `-h`, `--help` | The options |

Exit codes: `0` every universe green, `1` a universe failed, `2` the call was wrong and nothing ran.

### The report

| Field | Meaning |
|---|---|
| `status` | `OK`, `INVARIANT_VIOLATION`, `UNHANDLED_EXCEPTION`, `DEADLOCK`, `EVENT_LIMIT`, `EXTERNAL_TIMEOUT` or `NONDETERMINISM` |
| `seed` | The failing seed, in hex |
| `scenario`, `invariant`, `message` | What failed. For an exception, `invariant` is its class |
| `virtual_time_ms` | When, in the universe |
| `repro_cmd` | The command that runs this universe again, with its faults |
| `external_ms` | Real time spent waiting on the outside world, with `--replay` (absent when none) |
| `faults` | The enabled faults |
| `events`, `trace_digest`, `leaked_fibers` | With `--replay`: the events of the timeline, their digest, and the fibers still waiting at the end (absent when none) |
| `universes`, `first_seed`, `total_virtual_time_ms`, `real_time_ms` | The run over many seeds |
| `failures` | With `--keep-going`: every failing universe, when there is more than one |

### Timeline events

Each event has `seq`, `at_us` (virtual microseconds), `task` (0 is the simulator), `kind`, `detail`, and
where known `request_id` and `cause` (the event it answers).

| Kind | Recorded when |
|---|---|
| `task.spawn` | A fiber is spawned |
| `http.request`, `http.response` | A simulated client sends and receives |
| `sql`, `sql.lock_wait`, `sql.lock_timeout`, `sql.conflict` | The simulated database |
| `lock.wait`, `lock.granted` | A statement waits for a PostgreSQL lock another task holds, and gets it |
| `job.enqueued`, `job.scheduled`, `job.started`, `job.completed`, `job.retrying`, `job.dead` | The simulated worker |
| `fault` | A fault is injected |
| `exception` | The app reported an unhandled exception (what a 500 hides) |
| `point`, `note` | `point` and `note` |
| `task.error`, `failure` | An exception escaped a task; the universe failed |

## MCP tools

`bin/app_sim --mcp` speaks MCP's stdio transport.

| Tool | Arguments | Answer |
|---|---|---|
| `sim_run` | `seeds`, `seed`, `scenario`, `faults`, `chaos`, `fault_rate` | The report |
| `sim_replay` | `seed` (required), `scenario` (required when there are several), `faults`, `chaos`, `fault_rate`, `offset`, `limit`, `kinds`, `task` | The report and a page of events. The default page is the last 200 |
| `sim_list` | | Scenarios, invariants and faults |

The binary must be rebuilt after a code change; the server answers for the code it was built from.

## See also

* [Flight Recorder](flight-recorder.md)
* [Testing](testing.md)
* [Clock](clock.md)
