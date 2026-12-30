require "../catalog_map"

module Azu
  module Components
    module Dashboard
      # "Catalog" tab: the architecture map, then everything `Dev::Catalog` found: endpoints by service with their
      # contract and access rule, tables, and a card for each section an optional module adds.
      module CatalogSection
        # Titles of the sections Azu's modules add; another one is titled by its name.
        SECTION_TITLES = {
          "jobs" => "Jobs", "schedules" => "Schedules", "runs" => "Durable runs", "mailers" => "Mailers", "tools" => "Tools for agents (MCP)",
          "infrastructure" => "Infrastructure",
        }

        private def render_catalog : Nil
          catalog = Dev::Catalog.new
          seen = Dev::Seen.instance.lines
          render_map(catalog, Dev::CatalogMap.new(catalog))
          render_services(catalog, seen)
          catalog.tables.try { |tables| render_tables(tables) }
          catalog.sections.each { |name, entries| render_catalog_section(name, entries) unless entries.empty? }
        end

        private def render_map(catalog : Dev::Catalog, map : Dev::CatalogMap) : Nil
          card "Architecture map", "pipeline", meta: "#{map.boxes.size} boxes, #{map.lines.size} lines" do
            if map.boxes.empty?
              empty_state "Nothing to draw yet", "Routes, tables and jobs appear here once the app declares them.", "pipeline"
            else
              paragraph map_note(catalog, map), class: "azd-map-note"
              div id: "azd-map", class: "azd-mermaid", data_mermaid: "#{path}/mermaid.js", data_chart: "map", hidden: nil do
                pre map.mermaid
                div class: "azd-mermaid-out", role: "img", aria_label: "Architecture map; the same lines are listed below it", tabindex: "0"
              end
              render_map_list(map)
            end
          end
        end

        private def map_note(catalog : Dev::Catalog, map : Dev::CatalogMap) : String
          String.build do |io|
            io << "Solid lines are declared: foreign keys, and the job of a schedule. Dotted lines are what this process did since it started"
            if Dev::Traces.enabled?
              io << ": " << map.called << " of " << catalog.endpoints.size << " endpoints have been called, and the others have no dotted line yet."
            else
              io << ", which is not recorded: config.traces is off."
            end
            io << " Reads and writes in fibers the app starts itself can be missing."
            io << " So much was seen that new lines are no longer kept: clear the metrics to start again." if Dev::Seen.instance.full?
            io << " Too much to draw: " << map.omitted << " more boxes are left out." if map.omitted > 0
          end
        end

        private def render_map_list(map : Dev::CatalogMap) : Nil
          details class: "azd-map-list", open: nil, data_fold: "map" do
            summary "The lines as a list"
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
          code node[1]
        end

        private def render_services(catalog : Dev::Catalog, seen : Hash(Dev::Seen::Node, Array(Dev::Seen::Node))) : Nil
          routes = catalog.endpoints + catalog.channels
          card "Endpoints and channels", "routes", meta: "#{routes.size} in #{routes.map(&.service).uniq!.size} services" do
            next empty_state("No routes registered", "Routes declared with get/post/... appear here.", "routes") if routes.empty?
            div class: "azd-tree" do
              routes.group_by(&.service).to_a.sort_by!(&.first).each do |service, members|
                details class: "azd-group", open: nil, data_group: nil, data_fold: "service #{service}" do
                  summary do
                    icon "chevron"
                    span service, class: "azd-group-name"
                    span members.size.to_s, class: "azd-count"
                  end
                  members.each { |endpoint| render_catalog_endpoint(endpoint, seen[{"endpoints", endpoint.handler}]?) }
                end
              end
            end
          end
        end

        private def render_catalog_endpoint(endpoint : Dev::Catalog::Endpoint, used : Array(Dev::Seen::Node)?) : Nil
          details class: "azd-entry", data_fold: endpoint.id, data_filter: "#{endpoint.id} #{endpoint.handler} #{endpoint.summary} #{endpoint.tool} #{endpoint.access}" do
            summary do
              verb_chip endpoint.method
              code class: "azd-path" { render_path(endpoint.path) }
              span endpoint.access, class: "azd-handler"
            end
            div class: "azd-entry-body" do
              endpoint.summary.try { |summary| paragraph summary }
              facts do
                fact "Handler", endpoint.handler
                fact "Who may call it", endpoint.access
                fact "Answers", endpoint.response || "not described: its response is not JSON::Serializable" unless endpoint.method == "WS"
                endpoint.tool.try { |tool| fact "Tool for agents", tool }
                fact "Seen using", used_names(used)
              end
              render_fields(endpoint) unless endpoint.fields.empty?
              if Widgets::VERBS.includes?(endpoint.method)
                button "Try it in the REST client", type: "button", class: "azd-btn", data_action: "rest-try", data_verb: endpoint.method, data_path: endpoint.path
              end
            end
          end
        end

        private def used_names(used : Array(Dev::Seen::Node)?) : String
          return "not called yet" unless used
          used.empty? ? "nothing" : used.map { |node| "#{node[0].rchop('s')} #{node[1]}" }.sort!.join(", ")
        end

        private def render_fields(endpoint : Dev::Catalog::Endpoint) : Nil
          data_table "Fields of #{endpoint.id}", ["Field", "Type", "Required", "Rules"] do
            endpoint.fields.each do |field|
              tr do
                td field.name, class: "azd-mono"
                td field.type, class: "azd-mono"
                td field.required ? "yes" : ""
                td field.rules || "", class: "azd-mono azd-wrap"
              end
            end
          end
        end

        private def render_tables(tables : Array(DatabaseAdapter::Table)) : Nil
          card "Tables", "database", meta: "#{tables.size} declared" do
            next empty_state("No tables declared", "Tables of the CQL schema given to Azu::CQL.attach appear here.", "database") if tables.empty?
            div class: "azd-tree" do
              tables.each do |table|
                details class: "azd-entry", data_fold: "table #{table.name}", data_filter: "#{table.name} #{table.columns.map(&.name).join(' ')}" do
                  summary do
                    code table.name, class: "azd-path"
                    span "#{table.columns.size} columns", class: "azd-handler"
                  end
                  div class: "azd-entry-body" do
                    render_columns(table)
                    button "Browse the rows", type: "button", class: "azd-btn", data_action: "browse-table", data_table: table.name if provider.sql_playground?
                  end
                end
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
          card SECTION_TITLES[name]? || name.capitalize, "components", meta: entries.size.to_s do
            data_table SECTION_TITLES[name]? || name, ["Name", "About", "Uses"] do
              entries.each do |entry|
                about = entry.facts.compact_map { |fact, value| "#{fact}: #{value}" unless value.empty? }.join(" · ")
                uses = entry.links.map(&.[1]).join(", ")
                tr data_filter: "#{entry.name} #{about} #{uses}" do
                  td entry.name, class: "azd-mono"
                  td about, class: "azd-wrap"
                  td uses, class: "azd-mono"
                end
              end
            end
          end
        end
      end
    end
  end
end
