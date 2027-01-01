# A bank ledger with a race in it, and the simulation that finds the race.
#
#   crystal build playground/sim/ledger_sim.cr -Dazu_sim -o bin/ledger_sim
#   bin/ledger_sim --seeds 200                 # finds a seed where money appears or disappears
#   bin/ledger_sim --replay 0x... --trace-json # the timeline of that universe, statement by statement
#   LEDGER_FIXED=1 bin/ledger_sim --seeds 200 --chaos   # the corrected transfer stays green
#
# docs/how-to/testing/simulate-your-app.md walks through it.
require "../../src/azu/sim/sqlite"
require "../../src/azu/cql/cql"

module Ledger
  ACCOUNTS =         5
  OPENING  = 1_000_i64

  DB = Azu::CQL.schema(:ledger, Azu::Sim::SQLite.url) do
    table :accounts do
      primary :id, Int64
      column :balance, Int64
    end
  end

  def self.open_accounts : Nil
    DB.accounts.create!
    DB.with_connection do |connection|
      ACCOUNTS.times { |index| connection.exec("INSERT INTO accounts (id, balance) VALUES (?, ?)", index + 1, OPENING) }
    end
  end

  def self.total : Int64
    DB.with_connection(&.scalar("SELECT COALESCE(SUM(balance), 0) FROM accounts").as(Int64))
  end

  def self.lowest : Int64
    DB.with_connection(&.scalar("SELECT COALESCE(MIN(balance), 0) FROM accounts").as(Int64))
  end

  # Reads both balances, then writes what it computed from them (in one transaction, so nobody sees half a
  # transfer). Two transfers that read before either has written both write from the same stale numbers:
  # one of them is lost, and money appears or disappears.
  def self.transfer_racy(from : Int64, to : Int64, amount : Int64) : Bool
    source = DB.with_connection(&.scalar("SELECT balance FROM accounts WHERE id = ?", from).as(Int64))
    return false if source < amount
    target = DB.with_connection(&.scalar("SELECT balance FROM accounts WHERE id = ?", to).as(Int64))
    DB.transaction do |tx|
      tx.connection.exec("UPDATE accounts SET balance = ? WHERE id = ?", source - amount, from)
      tx.connection.exec("UPDATE accounts SET balance = ? WHERE id = ?", target + amount, to)
    end
    true
  end

  # One transaction, and the database does the arithmetic on the row as it is when the statement runs.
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

  struct TransferRequest
    include Azu::Request

    getter from : Int64 = 0_i64
    getter to : Int64 = 0_i64
    getter amount : Int64 = 0_i64
  end

  struct TransferResponse
    include Azu::Response

    def initialize(@done : Bool)
    end

    def render
      {done: @done}.to_json
    end
  end

  struct TransferEndpoint
    include Azu::Endpoint(TransferRequest, TransferResponse)

    def call : TransferResponse
      content_type "application/json"
      request = transfer_request
      done = if ENV["LEDGER_FIXED"]?
               Ledger.transfer(request.from, request.to, request.amount)
             else
               Ledger.transfer_racy(request.from, request.to, request.amount)
             end
      status 409 unless done
      TransferResponse.new(done)
    end
  end

  APP = Azu::App.new
  APP.routes { post "/transfers", TransferEndpoint }
end

Azu::Sim.setup { Ledger.open_accounts }

Azu::Sim.scenario "transfers" do |sim|
  sim.concurrently(sim.clients(8, Ledger::APP), times: 10) do |client, _|
    from = sim.rand(1..Ledger::ACCOUNTS)
    to = (from % Ledger::ACCOUNTS) + 1
    client.post "/transfers", json: {from: from, to: to, amount: sim.rand(1..200)}
  end
end

Azu::Sim.invariant "Ledger#zero_leakage" do
  total = Ledger.total
  expected = Ledger::ACCOUNTS * Ledger::OPENING
  total == expected || "the accounts hold #{total}, not the #{expected} they were opened with"
end

Azu::Sim.invariant "Ledger#no_overdraft" do
  Ledger.lowest >= 0 || "an account is overdrawn (#{Ledger.lowest})"
end

Azu::Sim.main
