require "../data_browser"
require "./editor"

module Azu
  module Components
    module Dashboard
      # The Browse section of the "Database" tab: the declared tables beside the SQL editor and one table of results,
      # which holds the rows of a table or the answer of a statement, whichever was asked for last. `database.js`
      # fills it: rows come from `<dashboard>/data` (`Dev::DataBrowser`), statements go to `<dashboard>/sql`
      # (`Dev::SQLBox`). The list of tables is drawn anew by a refresh; the rest is `data-keep`.
      module BrowseSection
        include Editor

        private abstract def provider : DashboardDataProvider

        private def render_browse : Nil
          unless provider.sql_playground?
            card "Browse", "database" do
              empty_state "No database to browse", "Attach one with Azu::CQL.schema or Azu::CQL.attach. In an app that has one, config.database.playground is off.", "database"
            end
            return
          end

          tables = provider.database_tables
          div class: "azd-browse" do
            render_table_list(tables)
            div id: "azd-browse-main", class: "azd-browse-main", data_keep: nil do
              div(id: "azd-sql-box") { render_sql_editor }
              render_results_card
            end
          end
        end

        # `data-schema` is what the script knows of the database: names and types, no values.
        private def render_table_list(tables : Array(DatabaseAdapter::Table)) : Nil
          card "Tables", "database", meta: "#{tables.size} declared" do
            tag "ul", id: "azd-tables", class: "azd-tables", data_schema: schema_json(tables), data_dialect: provider.database_dialect do
              tables.each do |table|
                li data_filter: "#{table.name} #{table.columns.map(&.name).join(' ')}" do
                  button type: "button", class: "azd-table-btn", data_action: "browse-table", data_table: table.name do
                    span table.name, class: "azd-mono azd-trunc"
                    span "#{table.columns.size} columns", class: "azd-muted azd-column-count"
                  end
                end
              end
            end
            paragraph "Tables of the declared schema are listed here. Any other is within reach of the SQL editor.", class: "azd-muted" if tables.empty?
          end
        end

        private def schema_json(tables : Array(DatabaseAdapter::Table)) : String
          JSON.build do |json|
            json.array do
              tables.each do |table|
                json.object do
                  json.field "name", table.name
                  json.field "columns", table.columns
                  json.field "references", table.references
                end
              end
            end
          end
        end

        private def render_results_card : Nil
          card "Results", "list", meta: "read-only" do
            div id: "azd-rows", class: "azd-rows", aria_live: "polite" do
              empty_state "Nothing asked yet", "Choose a table to read its rows, or run a statement: the answer appears here.", "database"
            end
          end
        end

        private def render_sql_editor : Nil
          card "SQL editor", "terminal", meta: "read-only, rolled back, development only" do
            div class: "azd-sql" do
              render_editor "azd-sql", "SQL statement", "Control+Enter Meta+Enter", value: "SELECT 1"
              div class: "azd-sql-actions" do
                button type: "button", class: "azd-btn azd-btn-primary", data_action: "sql-run", data_mode: "run" do
                  icon "play"
                  text "Run"
                end
                button "Explain", type: "button", class: "azd-btn", data_action: "sql-run", data_mode: "explain"
                button "Explain analyze", type: "button", class: "azd-btn", data_action: "sql-run", data_mode: "explain_analyze"
                render_history "azd-sql-history", "Recent statements"
              end
            end
          end
        end
      end
    end
  end
end
