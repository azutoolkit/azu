---
description: "Find a race condition with Azu Sim: write a scenario and an invariant, run seeds, replay the failing one, fix, and prove the fix."
---

# Simulate your app

This guide finds a lost update in a small ledger, reads the timeline of the universe where it happens,
and proves the fix. The whole example is `playground/sim/ledger_sim.cr` in the Azu repository.
[Deterministic simulation](../../explanation/simulation.md) explains what happens underneath.

Before you start: the simulation is a second program next to your app, compiled with `-Dazu_sim`.
Put it in `sim/` and never require `azu/sim` from the app itself.

## 1. Write the simulation

The app under test moves money between accounts. Its transfer reads both balances and then writes what
it computed from them:

<!-- skip -->
```crystal
def self.transfer(from : Int64, to : Int64, amount : Int64) : Bool
  source = DB.with_connection(&.scalar("SELECT balance FROM accounts WHERE id = ?", from).as(Int64))
  return false if source < amount
  target = DB.with_connection(&.scalar("SELECT balance FROM accounts WHERE id = ?", to).as(Int64))
  DB.transaction do |tx|
    tx.connection.exec("UPDATE accounts SET balance = ? WHERE id = ?", source - amount, from)
    tx.connection.exec("UPDATE accounts SET balance = ? WHERE id = ?", target + amount, to)
  end
  true
end
```

The simulation loads the app with the simulated database, seeds it, describes the traffic and states
what must always be true:

<!-- skip -->
```crystal
# sim/ledger_sim.cr
require "azu/sim/sqlite"
require "../src/app" # with the schema on Azu::Sim::SQLite.url

Azu::Sim.setup { Ledger.open_accounts } # runs before every universe, on an empty database

Azu::Sim.scenario "transfers" do |sim|
  sim.concurrently(sim.clients(8, Ledger::APP), times: 10) do |client, _|
    from = sim.rand(1..5)
    client.post "/transfers", json: {from: from, to: (from % 5) + 1, amount: sim.rand(1..200)}
  end
end

Azu::Sim.invariant "Ledger#zero_leakage" do
  total = Ledger.total
  total == 5_000 || "the accounts hold #{total}, not the 5000 they were opened with"
end

Azu::Sim.main
```

`sim.clients` are `Azu::Testing::Client`s on the simulated network. `sim.rand` and `sim.pick` draw from
the seed: use them, not `rand`, for the choices a scenario makes.

## 2. Run seeds

```bash
crystal build sim/ledger_sim.cr -Dazu_sim -o bin/ledger_sim
```

```bash
bin/ledger_sim --seeds 500 --seed 1 --json
```

```json
{
  "status": "INVARIANT_VIOLATION",
  "seed": "0x1",
  "scenario": "transfers",
  "invariant": "Ledger#zero_leakage",
  "message": "the accounts hold 5115, not the 5000 they were opened with",
  "virtual_time_ms": 33,
  "repro_cmd": "bin/ledger_sim --replay 0x1",
  "universes": 1,
  "first_seed": "0x1",
  "faults": [],
  "total_virtual_time_ms": 33,
  "real_time_ms": 188
}
```

The exit code is 1. Without `--seed` the first seed is random, so each run explores new universes;
with `--seed 1` a run is the same every time, which is what you want in CI.

## 3. Replay the seed

```bash
bin/ledger_sim --replay 0x1
```

The timeline shows every request, statement and lock wait with its virtual time and the task it ran in:

```text
  26.933 ms  task 9   sql            BEGIN
  27.535 ms  task 9   sql            UPDATE accounts SET balance = ? WHERE id = ?  [828, 3]
  28.199 ms  task 3   sql            SELECT balance FROM accounts WHERE id = ?  [3]
  28.400 ms  task 3   sql            BEGIN
  28.589 ms  task 9   sql            UPDATE accounts SET balance = ? WHERE id = ?  [1172, 4]
  29.152 ms  task 9   sql            COMMIT
  30.160 ms  task 3   sql            UPDATE accounts SET balance = ? WHERE id = ?  [960, 3]
  32.118 ms  task 3   sql            COMMIT
  33.574 ms  task 0   failure        INVARIANT_VIOLATION Ledger#zero_leakage: the accounts hold 5115, not the 5000 they were opened with
```

(Lines of other tasks are left out here.) Task 3 read account 3 while task 9's new balance for it
was not committed yet, so it saw the old one. It then wrote a balance computed from that old value
over task 9's result: a lost update.
`--replay 0x1 --trace-json` gives the same timeline as JSON.

## 4. Fix, and prove it

Let the database do the arithmetic on the row as it is when the statement runs, inside one transaction:

<!-- skip -->
```crystal
def self.transfer(from : Int64, to : Int64, amount : Int64) : Bool
  DB.transaction do |tx|
    debited = tx.connection.exec("UPDATE accounts SET balance = balance - ? WHERE id = ? AND balance >= ?", amount, from, amount)
    if debited.rows_affected == 0
      tx.rollback
      return false
    end
    tx.connection.exec("UPDATE accounts SET balance = balance + ? WHERE id = ?", amount, to)
  end
  true
end
```

Rebuild, replay the seed, then run fresh seeds with every fault switched on:

```bash
bin/ledger_sim --replay 0x1
```

```bash
bin/ledger_sim --seeds 500 --seed 3 --chaos
```

```text
OK: 500 universes, 36208 s of virtual time in 25.96 s (first seed 0x3, faults clock-skew,db-deadlock,db-disconnect,duplicate,job-crash,network)
```

## Let a coding agent run it

The binary serves itself as MCP tools:

```bash
claude mcp add azu-sim -- ./bin/ledger_sim --mcp
```

The agent calls `sim_run` after a change, and when a seed fails it calls `sim_replay` with that seed
to read the timeline a page at a time. [The reference](../../reference/api/sim.md#mcp-tools) lists the
tools. An agent without MCP uses `--json`, which prints one document and sets the exit code.

## Replay a production failure

With the [Flight Recorder](../../reference/api/flight-recorder.md) mounted, an unhandled exception in
production leaves a Replay Bundle. Copy it next to the simulation and tell the replay who sent the
recorded requests, because a bundle has no cookies:

<!-- skip -->
```crystal
Azu::Sim.replay_client do |sim, input|
  sim.client(Ledger::APP).tap { |client| client.login_with { |session| session["user_id"] = input.principal || "1" } }
end
```

```bash
bin/ledger_sim --replay-bundle tmp/flight/bundle-20261220T101502123-a1b2c3.json
```

```bash
bin/ledger_sim --replay-bundle tmp/flight/bundle-20261220T101502123-a1b2c3.json --seeds 500 --chaos
```

The first command replays the inputs with their recorded timing. The second runs 500 universes that
move each input by up to 50 milliseconds (`--jitter`) and inject faults; the one that fails prints a
seed, and that seed replays like any other.

## Jobs

`require "azu/sim/joobq"` makes the simulator the JoobQ worker. State what must happen to jobs:

<!-- skip -->
```crystal
require "azu/sim/joobq"

Azu::Sim.eventually("every job ends", within: 1.hour) { Azu::Sim::Jobs.settled? }
Azu::Sim.invariant("no job dies") { Azu::Sim::Jobs.dead.empty? }
```

With `--faults job-crash,duplicate` a job can run twice: the way to find a job that is not idempotent.

## In CI

```bash
bin/ledger_sim --seeds 300 --seed 1 --chaos
```

A fixed `--seed` makes the run repeatable; a nightly run without it explores new universes.
