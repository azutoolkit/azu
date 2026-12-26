# Loaded only by the program `Azu::Dev::CQLRunner` generates, never by an app: it runs the snippet and writes what
# came of it to `AZU_CQL_REPORT`.
require "json"
require "../../../azu"
require "../../cql"

module Azu
  module Dev
    module CQLProgram
      MAX_ROWS       =    200
      MAX_STATEMENTS =    100
      MAX_TEXT       = 20_000

      # Ends the transaction of a run that is not to be kept.
      private class Undo < Exception
        include CQL::Instrumentor::IntentionalRollback
      end

      # A table (`columns` and `rows`) or a value as text.
      record Value, text : String?, columns : Array(String)?, rows : Array(Array(String?))?, truncated : Bool do
        include JSON::Serializable
      end

      def self.run(&) : Nil
        # The app's log lines are not the snippet's output.
        ::Log.setup(:warn, ::Log::IOBackend.new(STDERR))
        commit = ENV["AZU_CQL_COMMIT"]? == "true"
        value = error = nil
        started = Time.instant
        begin
          adapter.transaction do
            value = describe(yield) # inside the transaction: a query may only run when it is read
            raise Undo.new unless commit
          end
        rescue Undo
        rescue ex
          error = "#{ex.class}: #{ex.message}"
        end
        STDOUT.flush
        report(value, error, commit && error.nil?, (Time.instant - started).total_milliseconds)
      end

      private def self.adapter : CQL::SchemaAdapter
        QueryStore.instance.adapter.as?(CQL::SchemaAdapter) || raise "No schema is attached: call Azu::CQL.attach { AppDB }"
      end

      private def self.report(value : Value?, error : String?, committed : Bool, ms : Float64) : Nil
        queries = QueryStore.instance.queries
        File.write(ENV["AZU_CQL_REPORT"], {
          value: value, error: error, committed: committed, ms: ms, statement_count: queries.size,
          statements: queries.first(MAX_STATEMENTS).map { |query| {sql: query.sql, ms: query.duration_ms, error: query.error} },
        }.to_json, perm: 0o600)
      end

      def self.describe(value) : Value
        if row = row(value)
          table([row], false)
        elsif value.is_a?(Enumerable) && !value.is_a?(Hash)
          describe_items(value)
        else
          text(value)
        end
      end

      # Records, named tuples and hashes become a table; a list of anything else is shown as it inspects.
      private def self.describe_items(items) : Value
        rows = [] of Hash(String, String?)
        taken = [] of String
        tabular = true
        items.each do |item|
          break if taken.size > MAX_ROWS
          taken << item.inspect
          if found = row(item)
            rows << found
          else
            tabular = false
          end
        end
        truncated = taken.size > MAX_ROWS
        return table(rows.first(MAX_ROWS), truncated) if tabular && !rows.empty?
        return Value.new("No rows", nil, nil, false) if taken.empty?
        cut("[#{taken.first(MAX_ROWS).join(",\n ")}]", truncated)
      end

      private def self.row(item) : Hash(String, String?)?
        fields = if item.responds_to?(:attributes)
                   item.attributes
                 elsif item.is_a?(NamedTuple)
                   item.to_h
                 elsif item.is_a?(Hash)
                   item
                 end
        return if !fields.is_a?(Hash) || fields.empty?
        row = {} of String => String?
        fields.each { |name, field| row[name.to_s] = cell(field) }
        row
      end

      private def self.cell(value) : String?
        case value
        when Nil    then nil
        when Bytes  then "<#{value.size} bytes>"
        when String then value
        when Time   then value.to_rfc3339
        else             value.to_s
        end
      end

      private def self.table(rows : Array(Hash(String, String?)), truncated : Bool) : Value
        columns = rows.flat_map(&.keys).uniq!
        Value.new(nil, columns, rows.map { |row| columns.map { |column| row[column]? } }, truncated)
      end

      private def self.text(value) : Value
        cut(value.is_a?(String) ? value : value.pretty_inspect, false)
      end

      private def self.cut(text : String, truncated : Bool) : Value
        Value.new(text[0, MAX_TEXT], nil, nil, truncated || text.size > MAX_TEXT)
      end
    end
  end
end
