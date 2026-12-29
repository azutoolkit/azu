# SQLite waits for another connection's lock (`busy_timeout`) by sleeping in C, which stops the thread, and with it every
# fiber: no request is served meanwhile, and the fiber that holds the lock cannot run to commit and give it up, so the
# wait always ends in "database is locked". Here the fiber waits instead. SQLite asks a connection's busy handler whether
# to wait; this one says no and notes that it was asked, and the statement runs again after a pause in Crystal. When
# waiting cannot help (the transaction read before it writes, so its snapshot is old) SQLite does not ask, and the
# error is raised at once, as before.
#
# The timeout is the connection's `busy_timeout`. `PRAGMA busy_timeout` therefore reads 0; a program that sets the
# pragma itself puts SQLite's own waiting back for that connection.
#
# `finished`: the application may require "sqlite3" after "azu/cql", or not at all.
macro finished
  {% if @top_level.has_constant?("SQLite3") %}
    lib LibSQLite3
      fun azu_busy_handler = sqlite3_busy_handler(SQLite3, (Void*, Int32 -> Int32), Void*) : Int32
    end

    # :nodoc:
    class Azu::CQL::SQLiteLockWait
      # Milliseconds before each new attempt, as SQLite's own handler waits
      PAUSES = [1, 2, 5, 10, 15, 20, 25, 25, 25, 50, 50, 100]

      getter timeout : Time::Span
      property? asked = false

      def initialize(@timeout : Time::Span)
      end

      def self.refuse(data : Void*, attempt : Int32) : Int32
        data.as(Azu::CQL::SQLiteLockWait).asked = true
        0
      end

      # Runs the block until it no longer meets a lock that is worth waiting for, or the timeout has passed. The block
      # returns its result and whether it met one.
      def run(&)
        deadline = nil.as(Time::Instant?)
        attempt = 0
        loop do
          self.asked = false
          result, locked = yield
          return result unless locked && asked?
          now = Time.instant
          deadline ||= now + timeout
          return result if now >= deadline
          sleep({PAUSES[attempt]? || PAUSES.last, (deadline - now).total_milliseconds.ceil.to_i}.min.milliseconds)
          attempt += 1
        end
      end
    end

    class SQLite3::Connection
      # :nodoc:
      getter azu_lock_wait : Azu::CQL::SQLiteLockWait? = nil

      def initialize(options : ::DB::Connection::Options, sqlite3_options : Options)
        previous_def
        timeout = sqlite3_options.busy_timeout.try(&.to_i?) || 0
        if timeout > 0
          wait = Azu::CQL::SQLiteLockWait.new(timeout.milliseconds)
          @azu_lock_wait = wait
          check LibSQLite3.azu_busy_handler(@db, ->Azu::CQL::SQLiteLockWait.refuse(Void*, Int32), wait.as(Void*))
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
          {error, error.code == LibSQLite3::Code::BUSY.value}
        end
        result.is_a?(SQLite3::Exception) ? raise(result) : result
      end
    end

    class SQLite3::Statement
      protected def perform_exec(args : Enumerable) : DB::ExecResult
        sqlite3_connection.azu_wait_for_lock { previous_def }
      rescue error : SQLite3::Exception
        # Otherwise closing the statement, and with it the pool, reports the same error once more
        LibSQLite3.reset(self)
        raise error
      end

      # SQLite is told to copy the value (SQLITE_TRANSIENT): it keeps only the address otherwise, where the garbage
      # collector does not see it, and other fibers run between binding a value and using it
      private def bind_arg(index, value : String)
        check LibSQLite3.bind_text(self, index, value, value.bytesize, AZU_COPY)
      end

      private def bind_arg(index, value : Bytes)
        check LibSQLite3.bind_blob(self, index, value, value.size, AZU_COPY)
      end

      private AZU_COPY = Proc(Void*, Nil).new(Pointer(Void).new(UInt64::MAX), Pointer(Void).null)
    end

    class SQLite3::ResultSet
      @azu_started = false

      private def step
        wait = sqlite3_statement.sqlite3_connection.azu_lock_wait
        # Only the first step can meet a lock; a row that was read is not read again
        return previous_def if wait.nil? || @azu_started

        again = false
        code = wait.run do
          LibSQLite3.reset(self) if again
          again = true
          answer = previous_def
          {answer, answer == LibSQLite3::Code::BUSY}
        end
        @azu_started = true
        code
      end
    end
  {% end %}
end
