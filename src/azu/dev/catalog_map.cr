require "./catalog"

module Azu
  module Dev
    # The architecture map: a box for each service, table, job, schedule, run and mailer of a `Catalog`, and for what the
    # application was seen calling. A solid line is declared (a foreign key, the job of a schedule); a dashed one is what
    # `Seen` recorded, so an endpoint nobody called yet has none. The "Map" part of the Catalog tab writes it into the page,
    # and `dev_dashboard/map.js` draws it.
    class CatalogMap
      # A box: the section it is from, its name, and a note under it.
      record Box, section : String, name : String, note : String? = nil do
        def node : Seen::Node
          {section, name}
        end
      end

      record Line, from : Seen::Node, to : Seen::Node, note : String?, seen : Bool

      # Boxes drawn: a chart of more can no longer be read, nor laid out in reasonable time.
      MAX_BOXES = 150

      # In the order they are kept when there are too many. `tools` and flags are not drawn.
      SECTIONS = %w[services tables jobs schedules runs mailers hosts models stores]

      getter boxes : Array(Box)
      getter lines : Array(Line)
      # Boxes left out by `MAX_BOXES`.
      getter omitted : Int32
      # The routes of each service, `GET /users`, and whether one served a request; nil for a channel, which is not recorded.
      getter routes : Hash(String, Array({String, Bool?}))

      def initialize(catalog : Catalog, seen : Seen = Seen.instance, max : Int32 = MAX_BOXES)
        used = seen.lines
        endpoints = catalog.endpoints + catalog.channels
        services = endpoints.to_h { |endpoint| {endpoint.handler, endpoint.service} }
        @routes = endpoints.group_by(&.service).transform_values(&.map do |endpoint|
          {endpoint.id, endpoint.method == "WS" ? nil : used.has_key?({"endpoints", endpoint.handler})}
        end)

        lines = declared(catalog)
        used.each do |from, targets|
          if from[0] == "endpoints"
            next unless service = services[from[1]]?
            from = {"services", service}
          end
          targets.each { |target| lines << Line.new(from, target, nil, true) unless target == from }
        end

        all = boxes_of(catalog)
        lines.each { |line| all[line.to] ||= Box.new(*line.to, note: note_of(line.to, catalog)); all[line.from] ||= Box.new(*line.from) }
        sorted = all.values.select { |box| SECTIONS.includes?(box.section) }.sort_by! { |box| {SECTIONS.index!(box.section), box.name} }
        @boxes = sorted.first(max)
        @omitted = sorted.size - @boxes.size
        drawn = @boxes.map(&.node).to_set
        @lines = lines.select { |line| drawn.includes?(line.from) && drawn.includes?(line.to) }.uniq!
      end

      # How many other boxes *box* uses, and how many use it.
      def degree(box : Box) : {Int32, Int32}
        {@lines.count { |line| line.from == box.node && line.to != box.node }, @lines.count { |line| line.to == box.node && line.from != box.node }}
      end

      private def boxes_of(catalog : Catalog) : Hash(Seen::Node, Box)
        found = {} of Seen::Node => Box
        add = ->(box : Box) { found[box.node] = box; nil }
        channels = catalog.channels.group_by(&.service)
        endpoints = catalog.endpoints.group_by(&.service)
        (endpoints.keys | channels.keys).each do |service|
          note = [count(endpoints[service]?, "endpoint"), count(channels[service]?, "channel")].compact.join(", ")
          add.call(Box.new("services", service, note))
        end
        catalog.tables.try(&.each { |table| add.call(Box.new("tables", table.name)) })
        catalog.sections.each do |section, entries|
          entries.each { |entry| add.call(Box.new(section, entry.name)) }
        end
        found
      end

      private def count(list : Array(Catalog::Endpoint)?, word : String) : String?
        list.try { |found| "#{found.size} #{word}#{"s" unless found.size == 1}" }
      end

      # A table the application used and does not declare is worth saying.
      private def note_of(node : Seen::Node, catalog : Catalog) : String?
        "not declared" if node[0] == "tables" && catalog.tables
      end

      private def declared(catalog : Catalog) : Array(Line)
        lines = [] of Line
        catalog.tables.try(&.each do |table|
          table.references.each { |key| lines << Line.new({"tables", table.name}, {"tables", key.table}, key.columns.join(", "), false) }
        end)
        catalog.sections.each do |section, entries|
          entries.each { |entry| entry.links.each { |target| lines << Line.new({section, entry.name}, target, nil, false) } }
        end
        lines.select { |line| SECTIONS.includes?(line.from[0]) }
      end
    end
  end
end
