require "json"
require "./sql_check"
require "./redaction"

module Azu
  # Database observability data model used by the dev dashboard. It is
  # ORM-agnostic: integrations (such as `azu/cql`) record into the store.

  # One executed SQL statement, tagged with the HTTP request that caused it.
  struct QueryMetric
    include JSON::Serializable

    getter id : Int64
    getter request_id : String?
    getter endpoint : String?
    getter method : String?
    getter path : String?
    getter fiber_id : UInt64
    getter sql : String
    getter normalized_sql : String
    getter operation : String
    getter table : String?
    getter params : Array(String)
    getter duration_ms : Float64
    getter rows : Int64?
    getter error : String?
    getter caller : String?
    getter transaction_id : Int64?
    getter started_ms : Int64
    # Time the statement waited for a pooled connection (part of `duration_ms`); 0 when the ORM does not report it.
    getter pool_wait_ms : Float64 = 0.0
    # Free-form tag the application set for the statement (`CQL::Telemetry.with_context`).
    getter context : String?
    # Database adapter that ran the statement ("SQLite", "Postgres", ...).
    getter adapter : String?
    # True when `params` holds the bound values (`database.show_params`) instead of `?` placeholders.
    getter? params_shown : Bool = false

    def initialize(@id, @request_id, @endpoint, @method, @path, @fiber_id, @sql, @normalized_sql,
                   @operation, @table, @params, @duration_ms, @rows, @error, @caller,
                   @transaction_id, @started_ms, @pool_wait_ms = 0.0, @context = nil, @adapter = nil, @params_shown = false)
    end

    def error? : Bool
      !@error.nil?
    end

    def select? : Bool
      @operation == "SELECT"
    end
  end

  # Lifecycle of one database transaction (`state`: open, committed, rolled_back).
  class TransactionMetric
    include JSON::Serializable

    getter id : Int64
    property state : String
    getter nested : Bool
    getter request_id : String?
    getter endpoint : String?
    getter started_ms : Int64
    property duration_ms : Float64
    property query_count : Int32
    property error : String?

    def initialize(@id, @state, @nested, @request_id, @endpoint, @started_ms,
                   @duration_ms = 0.0, @query_count = 0, @error = nil)
    end
  end

  # Connection pool snapshot.
  struct PoolSnapshot
    include JSON::Serializable

    getter open : Int32
    getter idle : Int32
    getter in_flight : Int32
    getter max : Int32

    def initialize(@open, @idle, @in_flight, @max)
    end

    # Connections currently checked out.
    def active : Int32
      {@open - @idle, 0}.max
    end

    # Active connections as a percentage of the pool limit (0 when unbounded).
    def usage_percent : Float64
      @max > 0 ? (active * 100.0 / @max).round(1) : 0.0
    end
  end

  # The same query shape executed repeatedly within one request.
  struct NPlusOneAlert
    include JSON::Serializable

    getter request_id : String?
    getter endpoint : String?
    getter path : String?
    getter normalized_sql : String
    getter sample_sql : String
    getter table : String?
    getter count : Int32
    getter total_ms : Float64
    getter caller : String?
    getter suggestion : String?

    def initialize(@request_id, @endpoint, @path, @normalized_sql, @sample_sql, @table,
                   @count, @total_ms, @caller, @suggestion)
    end
  end

  # Result of a read-only statement.
  struct SqlResult
    include JSON::Serializable

    getter columns : Array(String)
    getter rows : Array(Array(String?))
    getter duration_ms : Float64
    getter truncated : Bool
    # The columns whose name looks like a secret's: the dashboard shows their values on a click.
    getter secrets : Array(String)

    def initialize(@columns, @rows, @duration_ms, @truncated = false, @secrets = [] of String)
    end
  end

  # Hooks an ORM integration provides to the dashboard.
  abstract class DatabaseAdapter
    # Name of the database adapter ("SQLite", "Postgres", "CockroachDB", ...), for the pool card.
    def adapter_name : String?
    end

    # Where connections come from ("crystal-db pool", "native PostgreSQL engine"), for the pool card.
    def connection_source : String?
    end

    # Declared schema metadata; optional and never runs DDL.
    def schema_snapshot : JSON::Any?
      nil
    end

    # A column as the application declares it. *unique* when no two rows may have the same value in it.
    record Column, name : String, type : String, null : Bool, primary : Bool, unique : Bool = false do
      include JSON::Serializable
    end

    # A foreign key: these columns refer to the columns `references` of `table`.
    record Reference, columns : Array(String), table : String, references : Array(String) do
      include JSON::Serializable
    end

    # An index the application declares, with its columns in order. One over some rows only is left out.
    record Index, columns : Array(String), unique : Bool = false do
      include JSON::Serializable
    end

    # A table as the application declares it.
    record Table, name : String, columns : Array(Column), references : Array(Reference), indexes : Array(Index) = [] of Index do
      include JSON::Serializable
    end

    # The declared tables, for the catalog of the development dashboard; no query is run. Nil when the integration does
    # not say.
    def tables : Array(Table)?
    end

    # A relation of a model: how it is called, what kind it is ("has_many", "belongs_to", ...) and the model it leads to,
    # nil when that can be one of several.
    record Relation, name : String, kind : String, model : String? do
      include JSON::Serializable
    end

    # A model of the application: names only. `columns` is empty for a table the attached schema does not declare.
    record Model, name : String, table : String, columns : Array(Column), scopes : Array(String), relations : Array(Relation) do
      include JSON::Serializable
    end

    # The models, for what the dashboard's CQL Runner suggests; no query is run. Nil when the integration does not say.
    def models : Array(Model)?
    end

    # Runs read-only SQL (always rolled back) and returns columns and rows.
    abstract def read_only(sql : String, limit : Int32) : {Array(String), Array(Array(String?))}

    # A value the dashboard binds.
    alias Value = String | Int64 | Float64 | Bool

    # The same with bound values, in the placeholders of the `dialect`. Without it the data browser shows rows and
    # cannot filter them.
    def read_only(sql : String, params : Array(Value), limit : Int32) : {Array(String), Array(Array(String?))}
      return read_only(sql, limit) if params.empty?
      raise NotImplementedError.new("#{self.class.name}#read_only with values")
    end

    abstract def pool : PoolSnapshot?

    # Adapter name used to pick the EXPLAIN dialect: "sqlite", "postgres", ...
    abstract def dialect : String
  end

  # Pure query-analysis helpers (no I/O, easy to test).
  module QueryAnalysis
    extend self

    def normalize(sql : String) : String
      sql
        .gsub(/'[^']*+(?:''[^']*+)*+'/, "?")
        .gsub(/\$\d+/, "?")
        .gsub(/\b\d+(?:\.\d+)?\b/, "?")
        .gsub(/\bIN\s*\(\s*\?(?:\s*+,\s*+\?)*+\s*\)/i, "IN (?)")
        .gsub(/\s+/, " ")
        .strip
    end

    # A comment, or a literal in any of the ways databases write one. Without a step back (`*+`), for a literal may be long.
    LITERALS = /--[^\n]*|\/\*.*?\*\/|\$(\w*)\$.*?\$\1\$|[eE]'(?:[^'\\]++|\\.|'')*+'|'[^']*+(?:''[^']*+)*+'|"[^"]*+(?:""[^"]*+)*+"|\b0x[0-9a-f]+\b/mi
    # A name in double quotes, as opposed to a text of MySQL.
    QUOTED_NAME = /\A"[\w.$]{1,64}"\z/

    # The shape of a statement with no comment and no literal in it. Where a quote or a backslash is left over, what is a
    # literal depends on the server's settings, and only the operation is told.
    def shape(sql : String, adapter : String? = nil) : String
      names = !adapter.try(&.matches?(/mysql|maria/i))
      bare = sql.scrub.gsub(LITERALS) do |found|
        case found
        when .starts_with?("--"), .starts_with?("/*") then " "
        when .starts_with?('"')                       then names && found.matches?(QUOTED_NAME) ? found : "?"
        else                                               "?"
        end
      end
      return "#{operation(sql)[0, 20]} [statement withheld]" if bare.matches?(/['\\]/)
      normalize(bare)
    end

    def operation(sql : String) : String
      sql.lstrip.split(/\s+/, 2).first?.try(&.upcase) || ""
    end

    NAME = "[\\w.$]{1,128}"

    # Messages whose whole first line is server wording with no data in it, and the canonical text built from the
    # identifiers they name (only `[\w.$]{1,128}` is accepted as one). English servers only.
    NAMED_ERRORS = [
      {/\Arelation "(#{NAME})" does not exist\z/, %(relation "%s" does not exist)},
      {/\Acolumn "(#{NAME})" does not exist\z/, %(column "%s" does not exist)},
      {/\Acolumn "(#{NAME})" of relation "(#{NAME})" does not exist\z/, %(column "%s" of relation "%s" does not exist)},
      {/\Anull value in column "(#{NAME})" of relation "(#{NAME})" violates not-null constraint\z/, %(null value in column "%s" of relation "%s" violates not-null constraint)},
      {/\Anull value in column "(#{NAME})" violates not-null constraint\z/, %(null value in column "%s" violates not-null constraint)},
      {/\Aduplicate key value violates unique constraint "(#{NAME})"\z/, %(duplicate key value violates unique constraint "%s")},
      {/\Ainsert or update on table "(#{NAME})" violates foreign key constraint "(#{NAME})"\z/, %(insert or update on table "%s" violates foreign key constraint "%s")},
      {/\Aupdate or delete on table "(#{NAME})" violates foreign key constraint "(#{NAME})" on table "(#{NAME})"\z/, %(update or delete on table "%s" violates foreign key constraint "%s" on table "%s")},
      {/\AUNIQUE constraint failed: (#{NAME}(?:, #{NAME}){0,31})\z/, "UNIQUE constraint failed: %s"},
      {/\ACHECK constraint failed: (#{NAME})\z/, "CHECK constraint failed: %s"},
      {/\ANOT NULL constraint failed: (#{NAME})\z/, "NOT NULL constraint failed: %s"},
      {/\Ano such table: (#{NAME})\z/, "no such table: %s"},
      {/\Ano such column: (#{NAME})\z/, "no such column: %s"},
      {/\ATable '(#{NAME})' doesn't exist\z/, "Table '%s' doesn't exist"},
      {/\AUnknown column '(#{NAME})' in '(field list|where clause|order clause|on clause|group statement|having clause)'\z/, "Unknown column '%s' in '%s'"},
      {/\Asyntax error( at or near .*)?\z/, "syntax error"},
      {/\Anear .*: syntax error\z/, "syntax error"},
    ]

    # Value-free messages that are shown as they are.
    PLAIN_ERRORS = ["database is locked", "FOREIGN KEY constraint failed", "deadlock detected", "canceling statement due to statement timeout",
                    "canceling statement due to user request", "CHECK constraint failed"]

    # MySQL puts the value in the first line, so only a one-line message is recognised (the value cannot hide a line break).
    MYSQL_DUPLICATE = /\ADuplicate entry .* for key '(#{NAME})'\z/

    # What the dashboard shows of a database error while bound values must stay hidden: the exception class, its SQLSTATE
    # when it has one, and a canonical text only for a message shape recognised from its whole first line. Anything else
    # shows the class (and code) alone. Never raises.
    def safe_error(error : Exception) : String
      text = canonical_error(error.message.to_s)
      code = error.responds_to?(:sqlstate) ? error.sqlstate.to_s : ""
      label = code.matches?(/\A[0-9A-Z]{5}\z/) ? "#{error.class.name} (SQLSTATE #{code})" : error.class.name
      text ? "#{label}: #{text}" : label
    rescue
      error.class.name
    end

    # The canonical text of a recognised message, or nil.
    def canonical_error(message : String) : String?
      message = message.scrub
      first = message.split(/[\r\n]/, 2).first
      first = first.sub(/\A(?:ERROR|FATAL): /, "").sub(/ \(SQLSTATE [0-9A-Z]{5}\)\z/, "") # CQL's own wrapper
      if first == message && (found = MYSQL_DUPLICATE.match(first))
        return "Duplicate entry for key '#{found[1]}'"
      end
      return first if PLAIN_ERRORS.includes?(first)
      NAMED_ERRORS.each do |pattern, template|
        if found = pattern.match(first)
          return found.size == 1 ? template : template % found.captures.map(&.to_s)
        end
      end
      nil
    rescue
      nil
    end

    def table(sql : String) : String?
      sql.match(/\b(?:FROM|INTO|UPDATE|JOIN)\s+[`"\[]?(\w+)/i).try(&.[1])
    end

    # Words that follow one of the words `tables` looks for without being a table.
    NOT_TABLES = %w[select set of nowait skip lateral only unnest values]

    # Every table a statement names, without quotes and schema, in the order they appear. A name the statement gives a
    # subquery (`WITH recent AS`) is left out. Of a list (`FROM a, b`) only the first is found.
    def tables(sql : String) : Array(String)
      text = normalize(sql).gsub(/\b(?:EXTRACT|SUBSTRING|TRIM|OVERLAY)\s*\([^()]*\)/i, "?")
      own = text.scan(/(?:\bWITH\s+(?:RECURSIVE\s+)?|,\s*)[`"]?(\w+)[`"]?(?:\s*\([^()]*\))?\s+AS\s+(?:NOT\s+)?(?:MATERIALIZED\s+)?\(/i).map(&.[1].downcase)
      text.scan(/(?:(?<!DISTINCT )\bFROM|\bINTO|\bJOIN|(?<!FOR )(?<!DO )(?<!KEY )\bUPDATE)\s+(?:ONLY\s+)?(?:[`"\[]?\w+[`"\]]?\.)?[`"\[]?(\w+)/i)
        .map(&.[1]).reject { |name| own.includes?(name.downcase) || NOT_TABLES.includes?(name.downcase) }.uniq!
    end

    # Suggests an eager-load for `SELECT ... FROM children WHERE children.parent_id = ?`.
    def suggestion(normalized : String, table : String?) : String?
      return unless table && normalized.matches?(/\bWHERE\b.*\b\w*_id\b["`\]]?\s*=\s*\?/i)
      "Eager-load with preload(:#{table}) on the parent query"
    end

    # Groups repeated SELECT shapes per request. Only groups at/over `threshold` are alerts.
    def n_plus_one(queries : Array(QueryMetric), threshold : Int32) : Array(NPlusOneAlert)
      groups = Hash({String?, String}, Array(QueryMetric)).new
      queries.each do |query|
        next if !query.select? || query.request_id.nil?
        (groups[{query.request_id, query.normalized_sql}] ||= [] of QueryMetric) << query
      end

      alerts = [] of NPlusOneAlert
      groups.each_value do |group|
        next if group.size < threshold
        first = group.first
        alerts << NPlusOneAlert.new(
          first.request_id, first.endpoint, first.path, first.normalized_sql, first.sql, first.table,
          group.size, group.sum(&.duration_ms), first.caller, suggestion(first.normalized_sql, first.table)
        )
      end
      alerts.sort_by! { |alert| -alert.count }
    end

    # Whether `sql` is a single SELECT / WITH / EXPLAIN statement that writes nothing. One with comments is not: the
    # database may read them differently (`SQLCheck#statement` is the text without them).
    def read_only?(sql : String) : Bool
      check = SQLCheck.new(sql)
      check.write_problem.nil? && !check.comments?
    end

    # The statement the dashboard's SQL editor runs for `mode` ("run", "explain", "explain_analyze"), or nil when `sql`
    # is not allowed. EXPLAIN only wraps SELECT / WITH (EXPLAIN ANALYZE would execute it).
    def playground_sql(sql : String, mode : String, dialect : String) : String?
      check = SQLCheck.new(sql, dialect)
      return if check.problem
      case mode
      when "run"                        then check.statement
      when "explain", "explain_analyze" then explain_sql(check.statement, mode == "explain_analyze", dialect) if check.query?
      end
    end

    # The statement that asks for the plan of `statement`. With `analyze`, PostgreSQL runs it and reports real times;
    # elsewhere it is the plan alone (`analyzes?`).
    def explain_sql(statement : String, analyze : Bool, dialect : String) : String
      return "EXPLAIN QUERY PLAN #{statement}" if dialect == "sqlite"
      analyze && analyzes?(dialect) ? "EXPLAIN (ANALYZE, BUFFERS) #{statement}" : "EXPLAIN #{statement}"
    end

    # Whether `explain_sql` can run a statement and time it on this database.
    def analyzes?(dialect : String) : Bool
      dialect == "postgres"
    end
  end

  # Thread-safe, bounded store of recent queries/transactions for the dashboard.
  class QueryStore
    MAX_QUERIES      = 2_000
    MAX_TRANSACTIONS =   200

    @@instance = new
    @@mutex = Mutex.new

    def self.instance : QueryStore
      @@instance
    end

    @queries = Deque(QueryMetric).new
    @transactions = Deque(TransactionMetric).new
    @open_transactions = {} of Int64 => TransactionMetric
    @next_id = 0_i64
    @pool_provider : Proc(PoolSnapshot?)? = nil
    property adapter : DatabaseAdapter? = nil
    property? enabled : Bool = false
    # Set by `Dev::Observation`, for an app that is watched outside development: record although `database.instrument` is
    # off, find the line that sent a statement, and keep only a statement's shape and no value.
    property? collecting : Bool = false
    property? call_sites : Bool = false
    property? redact : Bool = false

    # The Browse section needs a database, the development environment and the config switch, judged by the
    # configuration of the app serving the request (the handler additionally requires a loopback client).
    def playground_available?(config : Configuration = Azu.current_config) : Bool
      config.database.playground? && config.env.development? && !@adapter.nil?
    end

    def pool_provider=(provider : Proc(PoolSnapshot?)?)
      @pool_provider = provider
    end

    def record_query(sql : String, params : Array(String), duration_ms : Float64, rows : Int64?,
                     error : String?, caller_location : String?, transaction_id : Int64?,
                     request_id : String?, endpoint : String?, method : String?, path : String?,
                     fiber_id : UInt64, operation : String? = nil, pool_wait_ms : Float64 = 0.0,
                     context : String? = nil, adapter : String? = nil, params_shown : Bool = false) : QueryMetric
      if redact?
        sql, params, params_shown, context = QueryAnalysis.shape(sql, adapter), params.map { "?" }, false, nil
        path = path.try { |target| Redaction.path(target) }
        error = error.try { |message| Redaction.text(message) }
      end
      normalized = QueryAnalysis.normalize(sql)
      metric = @@mutex.synchronize do
        @next_id += 1
        entry = QueryMetric.new(
          @next_id, request_id, endpoint, method, path, fiber_id, sql, normalized,
          operation || QueryAnalysis.operation(sql), QueryAnalysis.table(sql), params, duration_ms, rows, error,
          caller_location, transaction_id, Time.utc.to_unix_ms - duration_ms.to_i64,
          pool_wait_ms, context, adapter, params_shown
        )
        @queries << entry
        @queries.shift if @queries.size > MAX_QUERIES
        @open_transactions[transaction_id].try { |tx| tx.query_count += 1 } if transaction_id
        entry
      end
      warn_if_slow(metric)
      Instrumentation.report_query(metric)
      metric
    end

    # Slow-query alert: one warning per statement at or over `database.slow_query_ms` (0 disables it).
    private def warn_if_slow(metric : QueryMetric) : Nil
      threshold = Azu::CONFIG.database.slow_query_ms
      return if threshold <= 0 || metric.duration_ms < threshold
      origin = metric.endpoint.try { |name| " in #{name}" }
      sql = metric.sql.gsub(/\s+/, " ")
      sql = "#{sql[0, 300]}..." if sql.size > 300
      Azu::CONFIG.log.warn { "Slow query (#{metric.duration_ms.round(1)}ms, limit #{threshold.round(1)}ms)#{origin}: #{sql}" }
    end

    def record_transaction_begin(id : Int64, nested : Bool, request_id : String?, endpoint : String?) : Nil
      @@mutex.synchronize do
        tx = TransactionMetric.new(id, "open", nested, request_id, endpoint, Time.utc.to_unix_ms)
        @open_transactions[id] = tx
        @transactions << tx
        @transactions.shift if @transactions.size > MAX_TRANSACTIONS
      end
    end

    def record_transaction_end(id : Int64, committed : Bool, duration_ms : Float64, error : String? = nil) : Nil
      ended = @@mutex.synchronize do
        @open_transactions.delete(id).try do |tx|
          tx.state = committed ? "committed" : "rolled_back"
          tx.duration_ms = duration_ms
          tx.error = redact? ? error.try { |message| Redaction.text(message) } : error
          tx
        end
      end
      Instrumentation.report_transaction(ended) if ended
    end

    # Queries newer than `since` (an id), oldest first.
    def queries(since : Int64 = 0_i64, limit : Int32 = 500) : Array(QueryMetric)
      @@mutex.synchronize do
        result = @queries.select { |query| query.id > since }
        result.size > limit ? result.last(limit) : result
      end
    end

    def transactions(limit : Int32 = 50) : Array(TransactionMetric)
      @@mutex.synchronize { @transactions.to_a.last(limit).reverse }
    end

    def last_id : Int64
      @@mutex.synchronize { @next_id }
    end

    def pool : PoolSnapshot?
      @pool_provider.try(&.call) || @adapter.try(&.pool)
    end

    def n_plus_one(threshold : Int32 = 3) : Array(NPlusOneAlert)
      QueryAnalysis.n_plus_one(queries(0_i64, MAX_QUERIES), threshold)
    end

    def clear : Nil
      @@mutex.synchronize do
        @queries.clear
        @transactions.clear
        @open_transactions.clear
      end
    end
  end
end
