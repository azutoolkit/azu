module Azu
  module CQL
    # Gives the dashboard read-only SQL access and pool stats for a CQL schema.
    #
    # The schema may be given later as a block (`Azu::CQL.attach { AppDB }`): it is resolved the
    # first time the dashboard needs it. A schema that cannot be resolved or reached never breaks
    # the Database tab: the pool card is empty and the SQL editor reports the error.
    class SchemaAdapter < DatabaseAdapter
      @schema : ::CQL::Schema?
      @provider : Proc(::CQL::Schema)?
      @mutex = Mutex.new

      # How long the migrations read last are given again: a snapshot is taken every second.
      MIGRATIONS_AGE = 5.seconds

      private alias Applied = {version: String?, name: String?, status: String, applied_at: String?}
      @migrations : {Time::Instant, Array(Applied)}? = nil

      def initialize(@schema : ::CQL::Schema)
        @provider = nil
      end

      def initialize(@provider : Proc(::CQL::Schema))
        @schema = nil
      end

      # Runs one statement in a transaction that is always rolled back and returns
      # `{column_names, rows}` with at most `limit` rows (values as text, `nil` stays `nil`).
      # The caller validates the SQL (`SQLCheck`).
      def read_only(sql : String, limit : Int32) : {Array(String), Array(Array(String?))}
        read_only(sql, [] of DatabaseAdapter::Value, limit)
      end

      # The same with bound values.
      def read_only(sql : String, params : Array(DatabaseAdapter::Value), limit : Int32) : {Array(String), Array(Array(String?))}
        values = Array(DB::Any).new(params.size) { |index| params[index] }
        columns = [] of String
        rows = [] of Array(String?)
        schema.with_connection do |connection|
          connection.transaction do |transaction|
            transaction.connection.query(sql, args: values) do |result|
              columns = result.column_names
              while rows.size < limit && result.move_next
                rows << Array(String?).new(columns.size) { text(result.read) }
              end
            end
            raise DB::Rollback.new
          end
        end
        {columns, rows}
      end

      # The database's plan for `sql` with its bound values, one line per plan row. `analyze` runs the statement where
      # `QueryAnalysis.analyzes?`. Not counted as an application query.
      def explain(sql : String, params : Array(DB::Any), analyze : Bool) : String
        name = dialect
        statement = QueryAnalysis.explain_sql(sql, analyze, name)
        ::CQL::Execution.run(schema, statement, params, :explain, track: false) do |connection|
          connection.query(statement, args: params) do |rows|
            lines = [] of String
            lines << rows.column_names.join(" | ") if name == "mysql" # its plan is a table
            rows.each { lines << schema.adapter.dialect.format_plan_row(Array.new(rows.column_count) { rows.read.to_s }) }
            lines.join('\n')
          end
        end
      end

      # Runs the block in a transaction of the attached schema: committed when it returns, rolled back when it raises.
      # The dashboard's CQL runner runs a snippet in it.
      def transaction(&) : Nil
        schema.transaction { |_tx| yield }
      end

      # The declared tables, and the migrations the database has recorded.
      def schema_snapshot : JSON::Any?
        tables = schema.tables.first(100).map do |name, table|
          {name: name.to_s, columns: table.columns.first(100).map { |column, definition| {name: column.to_s, type: definition.type.to_s} }}
        end
        history = migrations
        JSON.parse({tables: tables, migration_version: history.first?.try(&.[:version]), migrations: history}.to_json)
      rescue
        nil
      end

      def tables : Array(DatabaseAdapter::Table)?
        schema.tables.values.map do |table|
          columns = table.columns.map do |name, column|
            null = column.responds_to?(:null?) && column.null?
            DatabaseAdapter::Column.new(name.to_s, column.type.to_s, null, primary?(table, name), unique?(table, name))
          end
          references = table.foreign_keys.map do |key|
            DatabaseAdapter::Reference.new(key.columns.map(&.to_s), key.references_table.to_s, key.references_columns.map(&.to_s))
          end
          DatabaseAdapter::Table.new(table.table_name.to_s, columns, references, indexes(table))
        end
      end

      private def indexes(table : ::CQL::Table) : Array(DatabaseAdapter::Index)
        found = table.indexes.compact_map { |index| DatabaseAdapter::Index.new(index.keys.map(&.to_s), index.unique?) unless index.where }
        found + table.unique_constraints.map { |constraint| DatabaseAdapter::Index.new(constraint.columns.map(&.to_s), true) }
      end

      # By itself: a part of a unique pair is not, and neither is a column that is unique among some rows only.
      private def unique?(table : ::CQL::Table, column : Symbol) : Bool
        definition = table.columns[column]
        return true if definition.responds_to?(:unique?) && definition.unique?
        table.unique_constraints.any? { |constraint| constraint.columns.map(&.to_s) == [column.to_s] } ||
          table.indexes.any? { |index| index.unique? && index.where.nil? && index.keys.map(&.to_s) == [column.to_s] }
      end

      private def primary?(table : ::CQL::Table, column : Symbol) : Bool
        table.composite_primary_key.try(&.includes?(column)) || table.columns[column].is_a?(::CQL::PrimaryKey)
      end

      def pool : PoolSnapshot?
        stats = schema.pool_stats
        PoolSnapshot.new(stats.open, stats.idle, stats.in_flight, stats.max)
      rescue
        nil
      end

      def dialect : String
        case schema.adapter
        when .postgres_compatible? then "postgres" # PostgreSQL and CockroachDB share EXPLAIN
        when .my_sql?              then "mysql"
        else                            "sqlite"
        end
      rescue
        "unknown" # plain EXPLAIN; the statement itself will report why the schema is unavailable
      end

      def adapter_name : String?
        schema.adapter.to_s
      rescue
        nil
      end

      # Which connection layer serves the schema: crystal-db's pool, CQL's native PostgreSQL engine, or another source.
      def connection_source : String?
        {% if ::CQL.has_constant?("ConnectionSource") %}
          source = schema.source
          {% if ::CQL.has_constant?("Postgres") && ::CQL::Postgres.has_constant?("EngineSource") %}
            return "native PostgreSQL engine" if source.is_a?(::CQL::Postgres::EngineSource)
          {% end %}
          source.is_a?(::CQL::DatabaseSource) ? "crystal-db pool" : source.class.name
        {% else %}
          "crystal-db pool"
        {% end %}
      rescue
        nil
      end

      private def schema : ::CQL::Schema
        @schema || @mutex.synchronize { @schema ||= @provider.not_nil!.call }
      end

      private def migrations : Array(Applied)
        now = Clock.instant
        if known = @migrations
          return known[1] if now - known[0] < MIGRATIONS_AGE
        end
        found = applied_migrations
        @migrations = {now, found}
        found
      end

      # The newest first; none when the application keeps no migrations.
      private def applied_migrations : Array(Applied)
        table = schema.adapter.dialect.quote_identifier(::CQL.config.migrations_table.to_s)
        _, rows = read_only("SELECT version, name, created_at FROM #{table} ORDER BY version DESC", 200)
        rows.map { |(version, name, applied_at)| {version: version, name: name, status: "applied", applied_at: applied_at} }
      rescue
        [] of Applied
      end

      private def text(value) : String?
        case value
        when Nil   then nil
        when Bytes then "<#{value.size} bytes>"
        else            value.to_s
        end
      end
    end
  end
end
