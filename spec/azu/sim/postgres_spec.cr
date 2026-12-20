# A real PostgreSQL inside the simulator. Needs AZU_TEST_PG_URL (as the CQL bridge specs do) and
# `crystal spec -Dazu_sim spec/azu/sim`; without either the examples are pending.
{% if flag?(:azu_sim) %}
  require "spec"
  require "../../../src/azu/sim/postgres"

  module PostgresSpec
    URL = ENV["AZU_TEST_PG_URL"]?

    class_getter db : DB::Database { DB.open(URL.not_nil!) }

    def self.run(seed : UInt64, faults = Azu::Sim::Faults.new, &block : Azu::Sim::Context ->) : Azu::Sim::Result
      scenario = Azu::Sim::Scenario.new("postgres", ->(context : Azu::Sim::Context) { block.call(context); nil })
      Azu::Sim::Runner.new(faults).run(scenario, seed)
    end

    def self.reset : Nil
      db.exec("DROP TABLE IF EXISTS azu_sim_counters")
      db.exec("CREATE TABLE azu_sim_counters (id int PRIMARY KEY, n int NOT NULL)")
      db.exec("INSERT INTO azu_sim_counters VALUES (1, 0), (2, 0)")
    end

    def self.count(id : Int32) : Int32
      db.query_one("SELECT n FROM azu_sim_counters WHERE id = $1", id, as: Int32)
    end

    # Four flows that each add one to a row inside a transaction and hold it a little: they queue on its lock.
    def self.increments(seed : UInt64) : Azu::Sim::Result
      run(seed) do |sim|
        sim.concurrently(4) do |_|
          sleep sim.rand(1..3).milliseconds
          db.transaction do |tx|
            tx.connection.exec("UPDATE azu_sim_counters SET n = n + 1 WHERE id = 1")
            sleep sim.rand(1..5).milliseconds
          end
        end
      end
    end
  end

  describe "Azu::Sim with PostgreSQL" do
    before_each do
      Azu::Sim.reset
      if url = PostgresSpec::URL
        Azu::Sim::Postgres.url = url
        PostgresSpec.reset
      end
    end

    it "queues transactions on a row lock and gives one seed one timeline" do
      next pending!("AZU_TEST_PG_URL is not set") unless PostgresSpec::URL

      first = PostgresSpec.increments(11_u64)
      first.status.should eq "OK"
      PostgresSpec.count(1).should eq 4
      kinds = first.trace.events.map(&.kind)
      kinds.should contain "lock.wait"
      kinds.count("lock.granted").should eq kinds.count("lock.wait")

      PostgresSpec.reset
      PostgresSpec.increments(11_u64).trace.digest.should eq first.trace.digest
      PostgresSpec.reset
      PostgresSpec.increments(12_u64).trace.digest.should_not eq first.trace.digest
    end

    it "lets exactly one of two racing flows take an advisory lock" do
      next pending!("AZU_TEST_PG_URL is not set") unless PostgresSpec::URL

      took = [] of Int32
      result = PostgresSpec.run(5_u64) do |sim|
        sim.concurrently(2) do |index|
          PostgresSpec.db.using_connection do |connection|
            next unless connection.query_one("SELECT pg_try_advisory_lock(7141)", as: Bool)
            took << index
            sleep 10.milliseconds
            connection.exec("SELECT pg_advisory_unlock(7141)")
          end
        end
      end
      result.status.should eq "OK"
      took.size.should eq 1
    end

    it "lets the server pick the victim of a real deadlock" do
      next pending!("AZU_TEST_PG_URL is not set") unless PostgresSpec::URL

      outcomes = [] of String
      result = PostgresSpec.run(9_u64) do |sim|
        sim.concurrently(2) do |index|
          first, second = index == 0 ? {1, 2} : {2, 1}
          begin
            PostgresSpec.db.transaction do |tx|
              tx.connection.exec("UPDATE azu_sim_counters SET n = n + 1 WHERE id = $1", first)
              sleep 5.milliseconds
              tx.connection.exec("UPDATE azu_sim_counters SET n = n + 1 WHERE id = $1", second)
            end
            outcomes << "committed"
          rescue ex : PQ::PQError
            outcomes << ex.fields.find!(&.name.==(:code)).message
          end
        end
      end
      result.status.should eq "OK"
      outcomes.sort.should eq ["40P01", "committed"]
    end

    it "injects deadlocks and lost connections on statements" do
      next pending!("AZU_TEST_PG_URL is not set") unless PostgresSpec::URL

      raised = [] of String
      result = PostgresSpec.run(3_u64, Azu::Sim::Faults.new(["db-deadlock"], 1.0)) do |_|
        PostgresSpec.db.exec("UPDATE azu_sim_counters SET n = 1 WHERE id = 1")
      rescue ex : PQ::PQError
        raised << ex.fields.find!(&.name.==(:code)).message
      end
      result.status.should eq "OK"
      raised.should eq ["40P01"]
      result.trace.events.map(&.detail).should contain "db-deadlock: UPDATE azu_sim_counters SET n = 1 WHERE id = 1"
      PostgresSpec.count(1).should eq 0

      result = PostgresSpec.run(3_u64, Azu::Sim::Faults.new(["db-disconnect"], 1.0)) do |_|
        PostgresSpec.db.exec("UPDATE azu_sim_counters SET n = 1 WHERE id = 1")
      rescue DB::ConnectionLost | DB::PoolRetryAttemptsExceeded
        raised << "lost"
      end
      result.status.should eq "OK"
      raised.should contain "lost"
    end

    it "drops a connection it disconnects, so the server releases what that session held" do
      next pending!("AZU_TEST_PG_URL is not set") unless PostgresSpec::URL

      key = 7_141_999_i64
      held = DB.connect(PostgresSpec::URL.not_nil!)
      held.query_one("SELECT pg_try_advisory_lock($1)", key, as: Bool).should be_true
      result = PostgresSpec.run(3_u64, Azu::Sim::Faults.new(["db-disconnect"], 1.0)) do |_|
        held.exec("SELECT 1")
      rescue DB::ConnectionLost
      end
      result.status.should eq "OK"
      held.closed?.should be_true

      DB.connect(PostgresSpec::URL.not_nil!) do |other|
        taken = false
        20.times do # the server ends the session a moment after the socket closes
          break if taken = other.query_one("SELECT pg_try_advisory_lock($1)", key, as: Bool)
          sleep 10.milliseconds
        end
        taken.should be_true
      end
    end
  end
{% end %}
