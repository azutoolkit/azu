require "json"
require "../query_store"
require "../flight_recorder/flight_recorder"

module Azu
  module Dev
    # The rows of one declared table, for the Browse section of the Database tab: a page at a time, sorted and filtered.
    #
    # It only reads, through `DatabaseAdapter#read_only`. A table or column is taken from the declared schema, never from
    # the request, and quoted; a value is bound. A column whose name looks like a secret's is not read until it is asked
    # for by name.
    class DataBrowser
      # Used by nothing: with no adapter class in the program (an app without a database integration) the compiler has
      # nothing to infer an adapter's answers from, and refuses what reads them.
      private class NoDatabase < DatabaseAdapter
        def tables : Array(Table)?
          [] of Table
        end

        def read_only(sql : String, limit : Int32) : {Array(String), Array(Array(String?))}
          {[] of String, [] of Array(String?)}
        end

        def pool : PoolSnapshot?
        end

        def dialect : String
          ""
        end
      end

      PAGE_SIZE   =     50
      MAX_PAGE    = 20_000
      MAX_FILTERS =     10
      # Counting stops here: a table can be large.
      COUNT_LIMIT = 10_000
      # Characters shown of one value.
      CELL_LIMIT = 500

      # What can be asked of a column; the last two take no value.
      OPERATORS = {
        "=" => "=", "!=" => "<>", "<" => "<", "<=" => "<=", ">" => ">", ">=" => ">=", "contains" => "LIKE",
        "is null" => "IS NULL", "is not null" => "IS NOT NULL",
      }

      class Refused < Exception
      end

      # A filter as the page sends it.
      struct Filter
        include JSON::Serializable

        getter column : String
        getter op : String
        getter value : String = ""

        def initialize(@column, @op, @value = "")
        end
      end

      # What the page asks for.
      struct Query
        include JSON::Serializable

        getter table : String
        getter sort : String?
        getter? desc : Bool = false
        getter filters : Array(Filter) = [] of Filter
        getter page : Int32 = 1
        # Columns that look like secrets and are to be shown.
        getter reveal : Array(String) = [] of String

        def initialize(@table, @sort = nil, @desc = false, @filters = [] of Filter, @page = 1, @reveal = [] of String)
        end
      end

      struct Page
        include JSON::Serializable

        getter table : String
        getter columns : Array(String)
        # The columns whose values were not read; a row holds `""` there, and null for null.
        getter hidden : Array(String)
        getter rows : Array(Array(String?))
        getter page : Int32
        getter? more : Bool
        # How many rows match, up to `COUNT_LIMIT`; null when there are more.
        @[JSON::Field(emit_null: true)]
        getter total : Int32?
        # The same as one statement, for the SQL editor.
        getter sql : String
        getter duration_ms : Float64

        def initialize(@table, @columns, @hidden, @rows, @page, @more, @total, @sql, @duration_ms)
        end
      end

      # Whether a column of this name is hidden until asked for: the names the Flight Recorder scrubs, the ones the
      # application added there included. An author is not a credential.
      def self.secret?(name : String) : Bool
        word = name.gsub(/author(?!iz)/i, "")
        word.matches?(Env::SENSITIVE) || FlightRecorder.recorder.scrub.any? { |pattern| name.matches?(pattern) }
      end

      @dialect : String

      def initialize(@adapter : DatabaseAdapter)
        @dialect = @adapter.dialect
      end

      def page(query : Query) : Page
        started = Time.instant
        table = table(query.table)
        raise Refused.new("At most #{MAX_FILTERS} filters") if query.filters.size > MAX_FILTERS
        number = query.page.clamp(1, MAX_PAGE)
        conditions = query.filters.map { |filter| Condition.new(column(table, filter.column), filter, @dialect) }
        hidden = table.columns.map(&.name).select { |name| DataBrowser.secret?(name) && !query.reveal.includes?(name) }
        order = order(table, query)

        params = [] of DatabaseAdapter::Value
        where = where(conditions) { |value| params << value; placeholder(params.size) }
        limit = "LIMIT #{PAGE_SIZE + 1} OFFSET #{(number - 1) * PAGE_SIZE}"
        rows = @adapter.read_only("SELECT #{selection(table, hidden)} FROM #{quote(table.name)}#{where}#{order} #{limit}", params, PAGE_SIZE + 1)[1]
        more = rows.size > PAGE_SIZE

        Page.new(table.name, table.columns.map(&.name), hidden, rows.first(PAGE_SIZE).map(&.map { |value| shorten(value) }), number, more,
          total(table, where, params), statement(table, conditions, order), (Time.instant - started).total_milliseconds)
      end

      private def table(name : String) : DatabaseAdapter::Table
        tables = @adapter.tables || raise Refused.new("The database integration does not say which tables there are")
        tables.find(&.name.==(name)) || raise Refused.new("No declared table has this name")
      end

      private def column(table : DatabaseAdapter::Table, name : String) : DatabaseAdapter::Column
        table.columns.find(&.name.==(name)) || raise Refused.new("#{table.name} has no such column")
      end

      # A hidden column's values stay in the database: only whether there is one is read.
      private def selection(table : DatabaseAdapter::Table, hidden : Array(String)) : String
        table.columns.join(", ") do |column|
          name = quote(column.name)
          hidden.includes?(column.name) ? "CASE WHEN #{name} IS NULL THEN NULL ELSE '' END" : name
        end
      end

      # The primary key goes last, so that rows that are equal otherwise keep their place from page to page.
      private def order(table : DatabaseAdapter::Table, query : Query) : String
        direction = query.desc? ? " DESC" : ""
        columns = table.columns.select(&.primary).map(&.name)
        if name = query.sort
          sorted = column(table, name).name
          columns = [sorted] + (columns - [sorted])
        end
        columns.empty? ? "" : " ORDER BY #{columns.join(", ") { |column| "#{quote(column)}#{direction}" }}"
      end

      private def where(conditions : Array(Condition), & : DatabaseAdapter::Value -> String) : String
        return "" if conditions.empty?
        " WHERE #{conditions.join(" AND ") { |condition| condition.sql(quote(condition.column.name)) { |value| yield value } }}"
      end

      private def total(table : DatabaseAdapter::Table, where : String, params : Array(DatabaseAdapter::Value)) : Int32?
        sql = "SELECT COUNT(*) FROM (SELECT 1 AS n FROM #{quote(table.name)}#{where} LIMIT #{COUNT_LIMIT + 1}) AS counted"
        count = @adapter.read_only(sql, params, 1)[1].first?.try(&.first?).try(&.to_i?) || 0
        count if count <= COUNT_LIMIT
      end

      private def statement(table : DatabaseAdapter::Table, conditions : Array(Condition), order : String) : String
        where = where(conditions) { |value| literal(value) }
        "SELECT #{table.columns.join(", ") { |column| quote(column.name) }}\nFROM #{quote(table.name)}#{where.sub(" WHERE", "\nWHERE")}#{order.sub(" ORDER", "\nORDER")}\nLIMIT #{PAGE_SIZE}"
      end

      private def literal(value : DatabaseAdapter::Value) : String
        return value.to_s unless value.is_a?(String)
        text = @dialect == "mysql" ? value.gsub('\\', "\\\\") : value
        "'#{text.gsub('\'', "''")}'"
      end

      private def quote(name : String) : String
        @dialect == "mysql" ? "`#{name.gsub('`', "``")}`" : %("#{name.gsub('"', "\"\"")}")
      end

      private def placeholder(index : Int32) : String
        @dialect == "postgres" ? "$#{index}" : "?"
      end

      private def shorten(value : String?) : String?
        return value if value.nil? || value.size <= CELL_LIMIT
        "#{value[0, CELL_LIMIT]}… (#{value.size} characters)"
      end

      # One filter, its value read as the column's type.
      private struct Condition
        getter column : DatabaseAdapter::Column

        @value : DatabaseAdapter::Value?

        def initialize(@column, filter : Filter, @dialect : String)
          @op = filter.op
          raise Refused.new("No such comparison") unless OPERATORS.has_key?(@op)
          @value = @op.starts_with?("is") ? nil : read(filter.value)
        end

        def sql(name : String, & : DatabaseAdapter::Value -> String) : String
          value = @value
          return "#{name} #{OPERATORS[@op]}" if value.nil?
          return "#{name} #{OPERATORS[@op]} #{yield value}" unless @op == "contains"
          "LOWER(CAST(#{name} AS #{@dialect == "mysql" ? "CHAR" : "TEXT"})) LIKE LOWER(#{yield value}) ESCAPE '!'"
        end

        private def read(text : String) : DatabaseAdapter::Value
          return "%#{text.gsub(/[!%_]/) { |found| "!#{found}" }}%" if @op == "contains"
          number(text.strip) || case @column.type
          when /\ABOOL/i          then truth(text.strip.downcase)
          when /\A(?:TIME|DATE)/i then @dialect == "postgres" ? text : text.rchop(" UTC")
          else                         text
          end
        end

        # The value of a column of numbers, nil for a column of anything else.
        private def number(text : String) : DatabaseAdapter::Value?
          case @column.type
          when /\]\z|\bARRAY\b/i                                   then nil
          when /\A(?:U|BIG|SMALL|TINY|MEDIUM)?INT(?:EGER|\d+)?\b/i then text.to_i64? || unreadable("a whole number")
          when /\A(?:REAL|FLOAT|DOUBLE)/i                          then text.to_f64? || unreadable("a number")
          when /\A(?:NUMERIC|DECIMAL)/i                            then exact(text)
          end
        end

        # An exact number stays text where the database reads it as the column's type.
        private def exact(text : String) : DatabaseAdapter::Value
          number = text.to_f64? || unreadable("a number")
          @dialect == "sqlite" ? number : text
        end

        private def truth(text : String) : Bool
          return true if text.in?("true", "t", "1", "yes")
          return false if text.in?("false", "f", "0", "no")
          unreadable("true or false")
        end

        private def unreadable(kind : String) : NoReturn
          raise Refused.new("#{@column.name} takes #{kind}")
        end
      end
    end
  end
end
