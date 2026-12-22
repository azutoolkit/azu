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
