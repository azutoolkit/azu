require "./sim"
require "sqlite3"

@[Link("sqlite3")]
lib LibSQLite3
  fun azu_sim_extended_errcode = sqlite3_extended_errcode(SQLite3) : Int32
  fun azu_sim_get_autocommit = sqlite3_get_autocommit(SQLite3) : Int32
end

module Azu
  module Sim
    # The database of a simulated app: one SQLite file in WAL mode, emptied before every universe.
    #
    # ```
    # require "azu/sim/sqlite"
    #
    # AppDB = Azu::CQL.schema(:app, Azu::Sim::SQLite.url) { ... }
    # Azu::Sim.setup { AppDB.accounts.create! }
    # ```
    #
    # Every statement is an event of the trace and takes a little virtual time, so requests overlap. A statement that finds the database
    # locked by another task's transaction waits in virtual time, the way a server database makes it wait, and
    # gives up after `lock_timeout`. The `db-deadlock` and `db-disconnect` faults fail statements.
    #
    # Isolation is SQLite's snapshot isolation: a transaction that read rows another transaction has changed
    # since fails when it writes (PostgreSQL's default READ COMMITTED would let it overwrite them silently).
    # `CURRENT_TIMESTAMP` and `datetime('now')` inside SQL read the real clock: bind `Time.utc` instead.
    module SQLite
      # Raised in place of a statement by the `db-deadlock` fault.
      class Deadlock < DB::Error
        def initialize(sql : String)
          super("deadlock detected (injected by azu sim) while running: #{sql}")
        end
      end

      private BUSY             =   5
      private LOCKED           =   6
      private BUSY_SNAPSHOT    = 517
      private ENDS_TRANSACTION = /\A\s*(COMMIT|END)/i
      # crystal-db names a savepoint after the connection's address, which differs between runs.
      private SAVEPOINT_ADDRESS = /\bcr_\d+_/
      private NEVER_FAILED      = /\A\s*(ROLLBACK|RELEASE|SAVEPOINT|PRAGMA)/i

      # How long, in virtual time, a statement waits for another task's transaction before it fails.
      class_property lock_timeout : ::Time::Span = 5.seconds

      @@path : String?

      def self.path : String
        @@path ||= begin
          directory = Dir.exists?("/dev/shm") ? "/dev/shm" : Dir.tempdir
          path = File.join(directory, "azu_sim_#{Process.pid}.db")
          at_exit { {path, "#{path}-wal", "#{path}-shm"}.each { |file| File.delete?(file) } }
          Sim.on_universe_start { reset }
          path
        end
      end

      # The connection URL of the simulated database.
      def self.url : String
        "sqlite3://#{path}?journal_mode=wal&busy_timeout=0&synchronous=off"
      end

      # Drops every table, view, index and trigger. Runs by itself before each universe.
      def self.reset : Nil
        DB.connect(url) do |connection|
          connection.exec("PRAGMA foreign_keys = OFF")
          objects = connection.query_all("SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' AND type IN ('table', 'view')", as: {String, String})
          objects.each { |(type, name)| connection.exec(%(DROP #{type.upcase} IF EXISTS "#{name.gsub('"', %(""))}")) }
          connection.exec("PRAGMA wal_checkpoint(TRUNCATE)")
        end
      end

      # :nodoc:
      #
      # Before a statement runs: a scheduling point, an event, and the statement faults.
      def self.before(statement : ::SQLite3::Statement, handle : LibSQLite3::SQLite3, args : Enumerable) : Nil
        return unless world = Sim.world?
        sql = statement.command
        world.work("sql", describe(sql, args))
        return if sql.matches?(NEVER_FAILED)
        # A deadlock victim is chosen while a statement waits for a lock, never at COMMIT
        if LibSQLite3.azu_sim_get_autocommit(handle) == 0 && !sql.matches?(ENDS_TRANSACTION) && world.inject?("db-deadlock", sql[0, 80])
          raise Deadlock.new(sql)
        end
        raise DB::ConnectionLost.new(statement.connection) if world.inject?("db-disconnect", sql[0, 80])
      end

      # The statement with its bound values, as the trace shows it (a simulation has no real secrets to hide).
      private def self.describe(sql : String, args : Enumerable) : String
        sql = sql.gsub(SAVEPOINT_ADDRESS, "cr_")
        text = sql.size > 300 ? "#{sql[0, 300]}..." : sql
        return text if args.empty?
        values = args.map { |arg| arg.is_a?(Bytes) ? "<#{arg.size} bytes>" : arg.inspect }.join(", ")
        "#{text}  [#{values.size > 200 ? "#{values[0, 200]}..." : values}]"
      end

      # :nodoc:
      #
      # Whether a statement that failed with *error* waits and runs again. *waited* is how long it has waited.
      def self.wait?(error : ::SQLite3::Exception, handle : LibSQLite3::SQLite3, waited : ::Time::Span) : ::Time::Span?
        return unless world = Sim.world?
        return unless error.code == BUSY || error.code == LOCKED
        return if world.driver?
        if LibSQLite3.azu_sim_extended_errcode(handle) == BUSY_SNAPSHOT
          world.event("sql.conflict", "this transaction read rows that another transaction has changed since")
          return
        end
        if waited >= lock_timeout
          world.event("sql.lock_timeout", "gave up after #{waited} waiting for another transaction")
          return
        end
        world.event("sql.lock_wait", "another transaction holds the write lock") if waited.zero?
        {waited, 1.millisecond}.max.clamp(1.millisecond, 50.milliseconds)
      end
    end
  end
end

class SQLite3::Statement
  protected def perform_query(args : Enumerable) : DB::ResultSet
    Azu::Sim::SQLite.before(self, sqlite3_connection.to_unsafe, args)
    previous_def
  end

  protected def perform_exec(args : Enumerable) : DB::ExecResult
    Azu::Sim::SQLite.before(self, sqlite3_connection.to_unsafe, args)
    waited = Time::Span.zero
    loop do
      return previous_def
    rescue error : SQLite3::Exception
      pause = Azu::Sim::SQLite.wait?(error, sqlite3_connection.to_unsafe, waited)
      raise error unless pause
      sleep pause
      waited += pause
    end
  end
end
