# SQLite waits for another connection's lock (`busy_timeout`) by sleeping in C, which stops the thread and with it every
# fiber: the one that holds the lock cannot run to commit, so when both are in this program the wait ends in "database is
# locked". Here only the fiber waits. SQLite asks a connection's busy handler whether to wait; for a statement that can
# run again, this one says no and notes that it was asked, and the statement runs again after a pause in Crystal.
# Anything else (opening a connection, a result set past its first row, a backup, a `PRAGMA`, which can answer that it
# met a lock without failing) keeps the wait in C. When waiting cannot help (a transaction that read before it writes,
# so its snapshot is old) SQLite does not ask, and the error is raised at once.
#
# Outside WAL a write that only waits for readers to finish keeps new ones out meanwhile, and running it again lets them
# in. So it first holds on in C, longer each time, or readers that overlap would keep it from ever writing.
#
# The timeout is the connection URL's `busy_timeout`. SQLite keeps either a handler or a timeout, so
# `PRAGMA busy_timeout` reads 0, and a program that sets the pragma itself puts SQLite's own wait back.
#
# A CQL that waits this way itself (`CQL::SQLiteLockWait`) is left to do it. `finished`: `sqlite3` may be required after
# `azu/cql`, or not at all. Checked against crystal-sqlite3 0.21.0 and 0.24.0 (recheck before moving it); a driver of
# another shape is left as it is.
macro finished
  {% if !::CQL.has_constant?(:SQLiteLockWait) && @top_level.has_constant?(:SQLite3) &&
          SQLite3.has_constant?(:Connection) && SQLite3.has_constant?(:Statement) &&
          SQLite3.has_constant?(:ResultSet) && SQLite3::Connection.has_method?(:build_prepared_statement) &&
          SQLite3::Statement.has_method?(:perform_exec) && SQLite3::Statement.has_method?(:bind_arg) &&
          SQLite3::Statement.has_method?(:sqlite3_connection) && SQLite3::ResultSet.has_method?(:step) &&
          SQLite3::ResultSet.has_method?(:sqlite3_statement) %}
    lib LibSQLite3
      fun azu_busy_handler = sqlite3_busy_handler(SQLite3, (Void*, Int32 -> Int32), Void*) : Int32
      fun azu_sleep = sqlite3_sleep(Int32) : Int32
      fun azu_file_control = sqlite3_file_control(SQLite3, UInt8*, Int32, Void*) : Int32
    end

    # :nodoc:
    # How one connection waits for a lock.
    class Azu::CQL::SQLiteLockWait
      # Milliseconds before each new attempt, as SQLite's own handler waits; the last one repeats
      PAUSES = [1, 2, 5, 10, 15, 20, 25, 25, 25, 50, 50, 100]

      # Milliseconds a write that keeps readers out holds on for before each new attempt; the last one repeats
      HOLDS = [10, 20, 40, 80, 100]

      LOCK_STATE   = 1 # SQLITE_FCNTL_LOCKSTATE
      PENDING_LOCK = 3 # taken, but for the readers that have not finished

      getter timeout : Time::Span
      @asked = false
      # How long the running statement waits in C, in milliseconds, and how long if it keeps readers out
      @patience : Int32
      @hold : Int32

      def initialize(@db : LibSQLite3::SQLite3, @timeout : Time::Span)
        @patience = @hold = @timeout.total_milliseconds.to_i
      end

      # The busy handler SQLite calls: 0 has the statement answer BUSY, 1 has SQLite try the lock again.
      def self.busy(data : Void*, attempt : Int32) : Int32
        data.as(Azu::CQL::SQLiteLockWait).busy(attempt)
      end

      def busy(attempt : Int32) : Int32
        @asked = true
        patience = @patience < @hold && keeps_readers_out? ? @hold : @patience
        pause = {pause(attempt), patience - waited(attempt)}.min
        return 0 unless pause > 0
        LibSQLite3.azu_sleep(pause)
        1
      end

      # Runs the block, which answers its result and whether that is BUSY, until it no longer meets a lock worth waiting
      # for or the timeout has passed.
      def run(&)
        deadline = nil.as(Time::Instant?)
        attempt = 0
        loop do
          result, busy = attempt_once(HOLDS[attempt]? || HOLDS.last) { yield }
          return result unless busy && @asked
          now = Time.instant
          deadline ||= now + @timeout
          return result if now >= deadline
          sleep({pause(attempt), (deadline - now).total_milliseconds.ceil.to_i}.min.milliseconds)
          attempt += 1
        end
      end

      private def attempt_once(hold : Int32, &)
        patience = @patience
        @asked = false
        @patience = 0
        @hold = {hold, patience}.min
        yield
      ensure
        @patience = @hold = patience if patience
      end

      # Whether the connection has its write lock and only waits for the readers there are.
      private def keeps_readers_out? : Bool
        state = 0
        LibSQLite3.azu_file_control(@db, nil, LOCK_STATE, pointerof(state).as(Void*)) == 0 && state >= PENDING_LOCK
      end

      # What SQLite slept before asking for the time number *attempt*, counted from 0.
      private def waited(attempt : Int32) : Int32
        total = 0
        PAUSES.each_with_index { |pause, index| total += pause if index < attempt }
        total + PAUSES.last * {attempt - PAUSES.size, 0}.max
      end

      private def pause(attempt : Int32) : Int32
        PAUSES[attempt]? || PAUSES.last
      end
    end

    class SQLite3::Connection
      # :nodoc:
      getter azu_lock_wait : Azu::CQL::SQLiteLockWait? = nil

      def initialize(options : ::DB::Connection::Options, sqlite3_options : Options)
        previous_def
        timeout = sqlite3_options.busy_timeout.try(&.to_i?) || 0
        if timeout > 0
          wait = Azu::CQL::SQLiteLockWait.new(@db, timeout.milliseconds)
          @azu_lock_wait = wait # SQLite keeps only its address
          check LibSQLite3.azu_busy_handler(@db, ->Azu::CQL::SQLiteLockWait.busy(Void*, Int32), wait.as(Void*))
        end
      end

      # Preparing reads the schema, which a writer that is committing can keep locked
      def build_prepared_statement(query) : Statement
        azu_wait_for_lock { previous_def }
      end

      # :nodoc:
      def azu_wait_for_lock(&)
        return yield unless wait = @azu_lock_wait
        result = wait.run do
          {yield, false}
        rescue error : SQLite3::Exception
          {error, error.code & 0xff == LibSQLite3::Code::BUSY.value}
        end
        result.is_a?(SQLite3::Exception) ? raise(result) : result
      end
    end

    class SQLite3::Statement
      protected def perform_exec(args : Enumerable) : DB::ExecResult
        return previous_def unless azu_repeatable?
        sqlite3_connection.azu_wait_for_lock { previous_def }
      rescue error : SQLite3::Exception
        # Otherwise closing the statement, and with it the pool, reports the same error once more
        LibSQLite3.reset(self)
        raise error
      end

      # Whether the statement can run again after a lock: not a `PRAGMA`, comments before it or not
      @azu_repeatable : Bool? = nil

      # :nodoc:
      def azu_repeatable? : Bool
        repeatable = @azu_repeatable
        return repeatable unless repeatable.nil?
        @azu_repeatable = !command.scrub.matches?(/\A(?:\s|--[^\n]*\n|\/\*.*?\*\/)*pragma\b/im)
      end

      # SQLite is told to copy the value (SQLITE_TRANSIENT): it keeps only the address otherwise, where the garbage
      # collector does not see it, and other fibers now run between binding a value and using it
      private def bind_arg(index, value : String)
        check LibSQLite3.bind_text(self, index, value, value.bytesize, AZU_COPY)
      end

      private def bind_arg(index, value : Bytes)
        check LibSQLite3.bind_blob(self, index, value, value.size, AZU_COPY)
      end

      private AZU_COPY = Proc(Void*, Nil).new(Pointer(Void).new(UInt64::MAX), Pointer(Void).null)
    end

    class SQLite3::ResultSet
      @azu_stepped = false

      private def step
        wait = sqlite3_statement.sqlite3_connection.azu_lock_wait
        # A statement that has given a row is not run again
        return previous_def if wait.nil? || @azu_stepped || !sqlite3_statement.azu_repeatable?

        again = false
        code = wait.run do
          LibSQLite3.reset(self) if again
          again = true
          answer = previous_def
          {answer, answer == LibSQLite3::Code::BUSY}
        end
        @azu_stepped = true
        code
      end
    end
  {% end %}
end
