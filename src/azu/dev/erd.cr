require "../query_store"

module Azu
  module Dev
    # The entity-relationship diagram of the declared tables, as data: which boxes to draw, which of their columns, and
    # where each line starts and ends. The "Data" part of the Catalog tab writes it into the page, and
    # `dev_dashboard/erd.js` places the boxes and draws the lines.
    class ERD
      # A foreign key: `columns` of the table `from` refer to `references` of `to`. *many* when several rows may refer to
      # the same one, *optional* when a row may refer to none.
      record Line, from : String, to : String, columns : Array(String), references : Array(String), many : Bool, optional : Bool do
        # `posts.author_id refers to authors.id: many to one, optional`
        def to_s(io : IO) : Nil
          io << from << '.' << columns.join(", ") << " refers to " << to << '.' << references.join(", ")
          io << (many ? ": many to one" : ": one to one")
          io << ", optional" if optional
        end
      end

      # *folded* are the columns shown only on request. A table that is only referred to is not *declared*.
      record Box, table : DatabaseAdapter::Table, folded : Set(String), declared : Bool = true do
        delegate name, columns, to: table
      end

      # Boxes drawn: with more, nobody can read the diagram. The best connected ones are kept.
      MAX_BOXES = 150
      # Columns a tall table shows at first, but for its keys, which are always there.
      SHOWN_COLUMNS = 12

      getter boxes : Array(Box)
      getter lines : Array(Line)
      # Tables left out by `MAX_BOXES`.
      getter omitted : Int32

      def initialize(tables : Array(DatabaseAdapter::Table))
        names = tables.map(&.name).to_set
        lines = tables.flat_map { |table| table.references.map { |key| line(table, key) } }
        missing = lines.map(&.to).uniq!.reject { |name| names.includes?(name) }
          .map { |name| DatabaseAdapter::Table.new(name, [] of DatabaseAdapter::Column, [] of DatabaseAdapter::Reference) }

        degree = Hash(String, Int32).new(0)
        lines.each { |line| [line.from, line.to].each { |name| degree[name] += 1 } }
        all = tables + missing
        kept = all.sort_by { |table| {-degree[table.name], table.name} }.first(MAX_BOXES)
        @omitted = all.size - kept.size
        drawn = kept.map(&.name).to_set
        @lines = lines.select { |line| drawn.includes?(line.from) && drawn.includes?(line.to) }
        @boxes = kept.sort_by(&.name).map { |table| Box.new(table, folded(table), names.includes?(table.name)) }
      end

      # The tables *name* is joined to by a line, without itself.
      def neighbours(name : String) : Array(String)
        @lines.compact_map { |line| line.from == name ? line.to : line.to == name ? line.from : nil }.uniq!.tap(&.delete(name)).sort!
      end

      # The columns of *table* that refer to another one.
      def self.foreign?(table : DatabaseAdapter::Table, column : String) : Bool
        table.references.any?(&.columns.includes?(column))
      end

      private def line(table : DatabaseAdapter::Table, key : DatabaseAdapter::Reference) : Line
        columns = table.columns.select { |column| key.columns.includes?(column.name) }
        primary = table.columns.select(&.primary)
        single = columns.any?(&.unique) || (!primary.empty? && primary.all? { |column| key.columns.includes?(column.name) })
        Line.new(table.name, key.table, key.columns, key.references, !single, columns.any?(&.null))
      end

      private def folded(table : DatabaseAdapter::Table) : Set(String)
        return Set(String).new if table.columns.size <= SHOWN_COLUMNS + 2 # a button for two would save nothing
        keys, others = table.columns.partition { |column| column.primary || ends?(table.name, column.name) || ERD.foreign?(table, column.name) }
        others.skip({SHOWN_COLUMNS - keys.size, 0}.max).map(&.name).to_set
      end

      private def ends?(table : String, column : String) : Bool
        @lines.any? { |line| line.to == table && line.references.includes?(column) }
      end
    end
  end
end
