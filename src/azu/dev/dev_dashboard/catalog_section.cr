require "../catalog_map"
require "../erd"

module Azu
  module Components
    module Dashboard
      # "Catalog" tab: what `Dev::Catalog` found, in parts: the architecture map, whose boxes open a
      # drawer (`BoxPage`), the tables, and a card for each entry an optional module adds.
      module CatalogSection
        abstract def path : String

        # Titles of the sections Azu's modules add; another one is titled by its name.
        SECTION_TITLES = {
          "jobs" => "Jobs", "schedules" => "Schedules", "runs" => "Durable runs", "mailers" => "Mailers", "tools" => "Tools for agents (MCP)",
          "infrastructure" => "Infrastructure",
        }

        # The parts of the tab a section belongs to; one that is not named here is in "More".
        SECTION_PARTS = {
          "jobs" => "work", "schedules" => "work", "runs" => "work", "mailers" => "work", "tools" => "agents", "infrastructure" => "infrastructure",
        }
        MAP_ICONS = {
          "services" => "components", "tables" => "database", "jobs" => "clock", "schedules" => "calendar", "runs" => "pipeline", "mailers" => "mail",
          "hosts" => "globe", "models" => "sparkle", "stores" => "cache",
        }
        PART_NAMES = {"work" => "Background work", "agents" => "Agents", "infrastructure" => "Infrastructure", "more" => "More"}

        private def render_catalog : Nil
          catalog = Dev::Catalog.new
          sections = catalog.sections.reject { |_, entries| entries.empty? }.group_by { |name, _| SECTION_PARTS[name]? || "more" }
          part_tabs "catalog", catalog_parts(catalog, sections) do |part|
            case part
            when "map"  then render_map(catalog, Dev::CatalogMap.new(catalog))
            when "data" then catalog.tables.try { |tables| render_data(tables) }
            else             sections[part].each { |name, entries| render_catalog_section(name, entries) }
            end
          end
        end

        # What the app has none of has no tab.
        private def catalog_parts(catalog : Dev::Catalog, sections) : Hash(String, {String, Int32?})
          parts = {} of String => {String, Int32?}
          parts["map"] = {"Map", nil}
          catalog.tables.try { |tables| parts["data"] = {"Data", tables.size} }
          PART_NAMES.each { |part, name| sections[part]?.try { |found| parts[part] = {name, found.sum(&.[1].size)} } }
          parts
        end

        private def render_map(catalog : Dev::Catalog, map : Dev::CatalogMap) : Nil
          card "Architecture map", "pipeline", meta: "#{map.boxes.size} boxes, #{map.lines.size} lines" do
            if map.boxes.empty?
              empty_state "Nothing to draw yet", "Routes, tables and jobs appear here once the app declares them.", "pipeline"
            else
              paragraph map_note(catalog, map), class: "azd-map-note"
              render_map_canvas(catalog, map)
              render_map_list(map)
            end
          end
        end

        private def render_map_canvas(catalog : Dev::Catalog, map : Dev::CatalogMap) : Nil
          div id: "azd-map", class: "azd-map", hidden: nil, data_map: map_lines(map) do
            canvas_tools "map"
            div class: "azd-canvas-view", role: "group", tabindex: "0", aria_label: "Architecture map. Arrow keys move the view, plus and minus zoom; Tab goes to the boxes" do
              div class: "azd-canvas" do
                map.boxes.each { |box| map_box(box, map.degree(box), catalog) }
              end
            end
            paragraph "Click a box for everything about it: its health, what a change reaches, and its code. Drag it to move it, drag the background to pan, and hold Ctrl or Cmd while " \
                      "scrolling to zoom.", class: "azd-canvas-legend"
          end
        end

        private def map_lines(map : Dev::CatalogMap) : String
          name = ->(node : Dev::Seen::Node) { "#{node[0]}/#{node[1]}" }
          map.lines.map { |line| {from: name.call(line.from), to: name.call(line.to), note: line.note, seen: line.seen} }.to_json
        end

        private def map_box(box : Dev::CatalogMap::Box, degree : {Int32, Int32}, catalog : Dev::Catalog) : Nil
          kind = box.section.rchop('s')
          div class: "azd-map-box", role: "button", tabindex: "0", data_box: "#{box.section}/#{box.name}", data_kind: box.section, data_words: box_words(box, catalog),
            title: box.name, aria_expanded: "false", aria_controls: "azd-box",
            aria_label: "#{box.name}, #{kind}#{box.note.try { |note| ", #{note}" }}: uses #{degree[0]}, used by #{degree[1]}" do
            span(class: "azd-map-icon") { icon MAP_ICONS[box.section] }
            span class: "azd-map-text" do
              span kind, class: "azd-lane-kind"
              strong box.name
              box.note.try { |note| span note, class: "azd-map-box-note" }
            end
          end
        end

        # What the quick filter finds a service by, beside its name.
        private def box_words(box : Dev::CatalogMap::Box, catalog : Dev::Catalog) : String?
          return unless box.section == "services"
          (catalog.endpoints + catalog.channels).select(&.service.==(box.name)).flat_map { |route| [route.id, route.handler, route.summary, route.tool] }.compact.join(' ')
        end

        private def map_note(catalog : Dev::Catalog, map : Dev::CatalogMap) : String
          String.build do |io|
            io << "Solid lines are declared: foreign keys, and the job of a schedule. Dashed lines are what this process did since it started"
            if Dev::Traces.enabled?
              calls = map.routes.values.flat_map(&.compact_map(&.[1]))
              io << ": " << calls.count(&.itself) << " of " << calls.size << " endpoints have been called, and the others have no dashed line yet."
            else
              io << ", which is not recorded: config.traces is off."
            end
            io << " Reads and writes in fibers the app starts itself can be missing."
            io << " So much was seen that new lines are no longer kept: clear the metrics to start again." if Dev::Seen.instance.full?
            io << " Too much to draw: " << map.omitted << " more boxes are left out." if map.omitted > 0
          end
        end

        private def render_map_list(map : Dev::CatalogMap) : Nil
          details class: "azd-map-list", id: "azd-map-list", open: nil, data_fold: "map" do
            summary "The map as a list"
            ul class: "azd-box-list" do
              map.boxes.each { |box| li(data_filter: "#{box.name} #{box.section}") { catalog_name(box.node) } }
            end
            if map.lines.empty?
              paragraph "No lines yet: declare a foreign key, or call an endpoint that uses a table."
            else
              data_table "Lines of the architecture map", ["From", "Uses", "How it is known"] do
                drawn = map.lines
                drawn.each do |line|
                  tr data_filter: "#{line.from[1]} #{line.to[1]}" do
                    td { catalog_name(line.from) }
                    td { catalog_name(line.to) }
                    td line.seen ? "seen" : "declared#{line.note.try { |note| ": #{note}" }}"
                  end
                end
              end
            end
          end
        end

        private def catalog_name(node : Dev::Seen::Node) : Nil
          span node[0].rchop('s'), class: "azd-lane-kind"
          text " "
          name = "#{node[0]}/#{node[1]}"
          a href: BoxPage.path(path, name), class: "azd-link", data_action: "box-open", data_box: name do
            code node[1]
          end
        end

        # A card that goes away with the quick filter when nothing in it matches.
        private def tile(name : String, about : String, code : Bool = false, &block : ->) : Nil
          tag "section", class: "azd-card azd-tile", data_group: nil do
            div class: "azd-card-head" do
              h3 name, class: code ? "azd-mono" : nil
              span about, class: "azd-card-meta"
            end
            div(class: "azd-card-body") { block.call }
          end
        end

        private def counted(size : Int32, word : String) : String
          "#{size} #{word}#{'s' if size != 1}"
        end

        # The diagram, which `dev_dashboard/erd.js` draws, and under it each table with its columns. Without the script the
        # list is all there is, so it is written open.
        private def render_data(tables : Array(DatabaseAdapter::Table)) : Nil
          return empty_state("No tables declared", "Tables of the CQL schema given to Azu::CQL.attach appear here.", "database") if tables.empty?
          erd = Dev::ERD.new(tables)
          card "Entity-relationship diagram", "database", meta: "#{counted(tables.size, "table")}, #{counted(erd.lines.size, "relation")}" do
            render_erd(erd)
            details class: "azd-map-list", id: "azd-erd-list", open: nil, data_fold: "erd" do
              summary "The tables as a list"
              render_tables(tables)
            end
          end
        end

        private def render_erd(erd : Dev::ERD) : Nil
          div id: "azd-erd", class: "azd-erd", hidden: nil, data_erd: erd_lines(erd) do
            canvas_tools "erd"
            div class: "azd-canvas-view", role: "group", tabindex: "0", aria_label: "Diagram of the tables. Arrow keys move the view, plus and minus zoom; Tab goes to the tables" do
              div class: "azd-canvas" do
                erd.boxes.each { |box| erd_table(box, erd.neighbours(box.name)) }
              end
            end
            paragraph class: "azd-canvas-legend" do
              text "The forked end of a line is many rows, a bar is one, a circle means there may be none. PK primary key, FK foreign key, UQ unique, ? may be null. " \
                   "Drag a table to move it, drag the background to pan, and hold Ctrl or Cmd while scrolling to zoom."
              text " Too many to draw: #{counted(erd.omitted, "more table")} only in the list." if erd.omitted > 0
            end
          end
        end

        private def erd_lines(erd : Dev::ERD) : String
          erd.lines.map do |line|
            {from: line.from, to: line.to, columns: line.columns, references: line.references, many: line.many, optional: line.optional, says: line.to_s}
          end.to_json
        end

        # The buttons over a diagram; *key* is its name in `canvas.js`.
        private def canvas_tools(key : String) : Nil
          div class: "azd-canvas-tools" do
            icon_button "Zoom out", "minus", "#{key}-zoom", data_by: "0.8"
            output "100%", class: "azd-canvas-scale", aria_label: "Zoom"
            icon_button "Zoom in", "plus", "#{key}-zoom", data_by: "1.25"
            button "Fit", type: "button", class: "azd-btn", data_action: "#{key}-fit"
            button "Reset layout", type: "button", class: "azd-btn", data_action: "#{key}-reset"
          end
        end

        private def erd_table(box : Dev::ERD::Box, neighbours : Array(String)) : Nil
          about = neighbours.empty? ? "no relations" : "related to #{neighbours.join(", ")}"
          div class: box.declared ? "azd-erd-table" : "azd-erd-table is-missing", role: "group", tabindex: "0", data_table: box.name,
            aria_label: "#{box.name}: #{box.declared ? counted(box.columns.size, "column") : "not declared"}, #{about}" do
            div class: "azd-erd-name" do
              strong box.name
              icon_button "Browse the rows of #{box.name}", "search", "browse-table", data_table: box.name if box.declared && provider.sql_playground?
            end
            box.declared ? erd_columns(box) : paragraph("not declared", class: "azd-erd-none")
          end
        end

        private def erd_columns(box : Dev::ERD::Box) : Nil
          ul do
            box.columns.each do |column|
              li class: box.folded.includes?(column.name) ? "is-folded" : nil, data_column: column.name do
                span erd_marks(box.table, column), class: "azd-erd-mark"
                span column.name, class: "azd-erd-column"
                span column.null ? "#{column.type}?" : column.type, class: "azd-erd-type"
              end
            end
          end
          return if box.folded.empty?
          button "#{box.folded.size} more columns", type: "button", class: "azd-erd-more", data_action: "erd-more", aria_expanded: "false"
        end

        private def erd_marks(table : DatabaseAdapter::Table, column : DatabaseAdapter::Column) : String
          marks = [] of String
          marks << "PK" if column.primary
          marks << "FK" if Dev::ERD.foreign?(table, column.name)
          marks << "UQ" if column.unique && !column.primary
          marks.join(' ')
        end

        private def render_tables(tables : Array(DatabaseAdapter::Table)) : Nil
          div class: "azd-tiles" do
            tables.each do |table|
              tile table.name, counted(table.columns.size, "column"), code: true do
                div data_filter: "#{table.name} #{table.columns.map(&.name).join(' ')}" do
                  render_columns(table)
                end
                button "Browse the rows", type: "button", class: "azd-btn", data_action: "browse-table", data_table: table.name if provider.sql_playground?
              end
            end
          end
        end

        private def render_columns(table : DatabaseAdapter::Table) : Nil
          data_table "Columns of #{table.name}", ["Column", "Type", "Null", "Refers to"] do
            table.columns.each do |column|
              key = table.references.find(&.columns.includes?(column.name))
              tr do
                td column.primary ? "#{column.name} (primary key)" : column.name, class: "azd-mono"
                td column.type, class: "azd-mono"
                td column.null ? "yes" : ""
                td key.try { |found| "#{found.table}.#{found.references[found.columns.index!(column.name)]}" } || "", class: "azd-mono"
              end
            end
          end
        end

        private def render_catalog_section(name : String, entries : Array(Instrumentation::CatalogEntry)) : Nil
          title = SECTION_TITLES[name]? || name.capitalize
          tag "section", class: "azd-catalog-section", data_group: nil do
            h3 do
              text title
              span entries.size.to_s, class: "azd-count"
            end
            div class: "azd-tiles" do
              entries.each { |entry| render_catalog_entry(name, entry) }
            end
          end
        end

        private def render_catalog_entry(section : String, entry : Instrumentation::CatalogEntry) : Nil
          known = entry.facts.reject { |_, value| value.empty? }
          uses = entry.links.map(&.[1]).join(", ")
          tag "article", class: "azd-card azd-tile", data_filter: "#{entry.name} #{known.map { |fact, value| "#{fact}: #{value}" }.join(' ')} #{uses}" do
            div class: "azd-card-body" do
              h4 entry.name, class: "azd-mono"
              facts do
                known.each { |name, value| fact name.capitalize, value }
                fact "Uses", uses unless uses.empty?
              end
            end
          end
        end
      end
    end
  end
end
