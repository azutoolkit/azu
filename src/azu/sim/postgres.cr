# CQL's native engine reads from its connections in fibers of its own, which would wait on the outside world
# forever; the crystal-db driver reads only while a statement runs. Set before the app defines its schema.
ENV["AZU_CQL_DRIVER"] = "db"

require "./sim"
require "pg"

module Azu
  module Sim
    # A real PostgreSQL database inside the simulator.
    #
    # ```
    # require "azu/sim/postgres" # before the app, so its schema uses the crystal-db driver
    # require "../src/app"
    #
    # Azu::Sim::Postgres.url = ENV["DATABASE_URL"]
    # Azu::Sim.on_universe_start { |_| AppDB.exec("TRUNCATE accounts RESTART IDENTITY CASCADE") }
    # ```
    #
    # Every statement is an event of the trace and takes a little virtual time, like `azu/sim/sqlite`. The
    # round trip itself is a wait on the outside world (`World#external`): nothing else runs meanwhile, so
    # statements reach the server one at a time, in the order the seed chose.
    #
    # Locks are the server's own. A statement that waits for a row or advisory lock held by a parked task would
    # hold up the universe, so the world asks `pg_locks` on a connection of its own how many backends wait;
    # when every open wait is accounted for, those tasks count as parked until the lock is granted. A real
    # deadlock is resolved by the server after its `deadlock_timeout`.
    #
    # The `db-deadlock` fault fails a statement with SQLSTATE 40P01 before it is sent (the server's transaction
    # is not aborted, as a real deadlock would abort it); `db-disconnect` drops the connection. Neither hits
    # BEGIN, COMMIT, ROLLBACK, SAVEPOINT, RELEASE or SET.
    module Postgres
      # crystal-db names a savepoint after the connection's address, which differs between runs.
      private SAVEPOINT_ADDRESS = /\bcr_\d+_/
      private NEVER_FAILED      = /\A\s*(BEGIN|START|COMMIT|END|ROLLBACK|RELEASE|SAVEPOINT|SET|SHOW|RESET)\b/i

      # The database the app uses: the probe connects to it to read `pg_locks`. Without it a statement that
      # waits for a lock holds up the universe until `World#external_limit`.
      class_property url : String?

      # Backends of the database that wait for a lock, without the probe's own.
      PROBE = <<-SQL
        SELECT count(DISTINCT l.pid)::int FROM pg_locks l JOIN pg_stat_activity a ON a.pid = l.pid
        WHERE NOT l.granted AND a.datname = current_database() AND l.pid <> pg_backend_pid()
        SQL

      @@probe : DB::Connection?

      # :nodoc:
      #
      # Gives *world* the lock probe. Runs before every universe.
      def self.install(world : World) : Nil
        world.lock_probe = url ? -> { waiting } : nil
      end

      # How many backends of the database wait for a lock right now.
      def self.waiting : Int32
        probe.query_one(PROBE, as: Int32)
      rescue DB::ConnectionLost | IO::Error
        @@probe = nil
        probe.query_one(PROBE, as: Int32)
      end

      private def self.probe : DB::Connection
        @@probe ||= DB.connect(url || raise ArgumentError.new("Azu::Sim::Postgres.url is not set"))
      end

      # :nodoc:
      #
      # Before a statement is sent: a scheduling point, an event, and the statement faults.
      def self.before(statement : ::PG::Statement, args : Enumerable) : Nil
        return unless world = Sim.world?
        return if world.driver?
        sql = statement.command
        world.work("sql", describe(sql, args))
        return if sql.matches?(NEVER_FAILED)
        raise deadlock(sql) if world.inject?("db-deadlock", sql[0, 80])
        if world.inject?("db-disconnect", sql[0, 80])
          # Closed for real, as a dropped connection is: the pool discards it and the server ends the session,
          # releasing its locks. A connection left open would keep them into later steps and universes.
          statement.connection.close
          raise DB::ConnectionLost.new(statement.connection)
        end
      end

      # What the server raises for a deadlock victim, as `PQ::PQError` carries it.
      def self.deadlock(sql : String) : PQ::PQError
        fields = [
          PQ::Frame::ErrorResponse::Field.new(:severity, "ERROR", 'S'.ord.to_u8),
          PQ::Frame::ErrorResponse::Field.new(:code, "40P01", 'C'.ord.to_u8),
          PQ::Frame::ErrorResponse::Field.new(:message, "deadlock detected (injected by azu sim) while running: #{sql[0, 200]}", 'M'.ord.to_u8),
        ]
        PQ::PQError.new(fields)
      end

      # The statement with its bound values, as the trace shows it.
      private def self.describe(sql : String, args : Enumerable) : String
        sql = sql.gsub(SAVEPOINT_ADDRESS, "cr_")
        text = sql.size > 300 ? "#{sql[0, 300]}..." : sql
        return text if args.empty?
        values = args.map { |arg| arg.is_a?(Bytes) ? "<#{arg.size} bytes>" : arg.inspect }.join(", ")
        "#{text}  [#{values.size > 200 ? "#{values[0, 200]}..." : values}]"
      end

      Sim.on_universe_start { |world| install(world) }
    end
  end
end

# A connection is opened when the pool has none to spare, which depends on the universes before: its SCRAM
# nonce must not come from the universe's random stream.
class PQ::Connection
  def connect(*, replication : String? = nil)
    Azu::Sim.real_random { previous_def }
  end
end

# `perform_exec` runs through `perform_query` in pg, so this one seam sees every statement once.
class PG::Statement
  protected def perform_query(args : Enumerable) : ResultSet
    Azu::Sim::Postgres.before(self, args)
    previous_def
  end
end
