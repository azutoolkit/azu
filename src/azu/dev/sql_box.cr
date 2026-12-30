require "levenshtein"
require "./data_browser"

module Azu
  module Dev
    # The SQL editor of the Database tab: checks one statement, and runs it in a transaction that is always rolled back.
    # Whether it only reads is `SQLCheck`'s to say; whether its tables and columns exist, the database's, which plans the
    # statement without running it.
    class SQLBox
      ROW_LIMIT = 200
      MODES     = %w[run explain explain_analyze validate]

      # Why a statement was not run, and where in it: lines and columns count from 1, `offset` and `length` are in
      # characters. The place is left out when it is not known.
      struct Problem
        include JSON::Serializable

        getter error : String
        getter line : Int32?
        getter column : Int32?
        getter offset : Int32?
        getter length : Int32?
        # A declared name close to one the database does not know.
        getter suggestion : String?

        def initialize(@error, sql : String = "", offset : Int32? = nil, size : Int32 = 1, @suggestion = nil)
          return unless offset
          before = sql[0, offset]
          @offset = offset
          @length = size
          @line = before.count('\n') + 1
          @column = offset - (before.rindex('\n') || -1)
        end
      end

      # The statement may not run: it is not one statement that reads.
      class Refused < Exception
        getter problem : Problem

        def initialize(@problem, cause : Exception? = nil)
          super(@problem.error, cause)
        end
      end

      # The database refused the statement or failed at it.
      class Failed < Refused
      end

      # What the validator says. `planned` is whether the database was asked too.
      struct Verdict
        include JSON::Serializable

        getter? valid : Bool
        getter? planned : Bool

        def initialize(@valid, @planned)
        end
      end

      def initialize(@adapter : DatabaseAdapter)
      end

      # Raises `Refused` or `Failed` when the statement cannot run. An EXPLAIN is not planned: some databases would run it.
      def validate(sql : String) : Verdict
        check = checked(sql)
        return Verdict.new(true, false) unless check.query?
        plan(sql, check, "explain", 1)
        Verdict.new(true, true)
      end

      def run(sql : String, mode : String) : SqlResult
        check = checked(sql)
        if mode != "run" && !check.query?
          raise Refused.new(Problem.new("Explain works on a statement that begins with SELECT or WITH", sql, check.tokens.first.offset, check.tokens.first.text.size))
        end
        started = Time.instant
        columns, rows = plan(sql, check, mode, ROW_LIMIT + 1)
        elapsed = (Time.instant - started).total_milliseconds
        SqlResult.new(columns, rows.first(ROW_LIMIT), elapsed, rows.size > ROW_LIMIT, columns.select { |name| DataBrowser.secret?(name) })
      end

      private def checked(sql : String) : SQLCheck
        check = SQLCheck.new(sql, @adapter.dialect)
        check.problem.try { |found| raise Refused.new(Problem.new(found.message, sql, found.offset, found.size)) }
        check
      end

      private def plan(sql : String, check : SQLCheck, mode : String, limit : Int32) : {Array(String), Array(Array(String?))}
        statement = check.statement
        sent = mode == "run" ? statement : QueryAnalysis.explain_sql(statement, mode == "explain_analyze", @adapter.dialect)
        begin
          @adapter.read_only(sent, limit)
        rescue ex
          raise Failed.new(describe(ex, sql, check, sent.size - statement.size), cause: ex)
        end
      end

      # The database's words when all they quote was typed here, else what `QueryAnalysis.safe_error` leaves of them: an
      # error of a running statement can quote a row.
      private def describe(error : Exception, sql : String, check : SQLCheck, prefix : Int32) : Problem
        words = own_words(error, sql)
        return Problem.new(Azu.current_config.show_database_params? ? (error.message || error.class.name) : QueryAnalysis.safe_error(error)) unless words

        if token = named(words, check)
          Problem.new(words, sql, token.offset, token.text.size, suggestion(words, token, check))
        elsif at = error.responds_to?(:position) ? error.position.as?(Int32) : nil
          Problem.new(words, sql, (at - 1 - prefix).clamp(0, {sql.size - 1, 0}.max))
        elsif words.matches?(/incomplete input|at end of input/)
          last = check.tokens.last
          Problem.new(words, sql, last.offset, last.text.size)
        else
          Problem.new(words)
        end
      end

      private def own_words(error : Exception, sql : String) : String?
        # CQL's PostgreSQL engine leaves the server's sentence out of `message`, since it can quote a value.
        said = error.responds_to?(:server_message) ? error.server_message : error.message
        first = said.to_s.scrub.each_line.first? || return
        first = first.sub(/\A(?:ERROR|FATAL): /, "").sub(/ \(SQLSTATE [0-9A-Z]{5}\)\z/, "")
        quoted = first.scan(/"([^"]*)"|'([^']*)'/).map { |found| found[1]? || found[2] }
        plain = quoted.all? { |text| sql.includes?(text) || sql.includes?(text.split('.').last) }
        first if plain && first.presence && (quoted.present? || first.matches?(/syntax|no such|incomplete|does not exist|ambiguous|must appear|misuse|wrong number/))
      end

      # The token an error is about, when the statement has it once, or names something unknown by it.
      private def named(words : String, check : SQLCheck) : SQLCheck::Token?
        found = words.match(/near "([^"]+)"|(?:no such (?:table|column|function): |(?:relation|column|function|Unknown column|Table) ["']?)([\w.$]+)/) || return
        text = (found[1]? || found[2]).split('.').last
        same = check.tokens.select { |token| token.text.strip("\"`[]").compare(text, case_insensitive: true) == 0 }
        same.first? if same.size == 1 || found[2]?
      end

      # The declared name closest to one the database does not know: a table, or a column of a table the statement names.
      private def suggestion(words : String, token : SQLCheck::Token, check : SQLCheck) : String?
        return unless (tables = @adapter.tables) && words.matches?(/no such (?:table|column)|does(?: not|n't) exist|Unknown column/)
        names = if words.matches?(/no such table|relation|\ATable/)
                  tables.map(&.name)
                else
                  used = check.names.map(&.text.strip("\"`[]").downcase)
                  named = tables.select { |table| used.includes?(table.name.downcase) }
                  (named.empty? ? tables : named).flat_map(&.columns.map(&.name)).uniq!
                end
        name = token.text.strip("\"`[]")
        Levenshtein.find(name, names, tolerance: name.size < 4 ? 1 : 2)
      end
    end
  end
end
