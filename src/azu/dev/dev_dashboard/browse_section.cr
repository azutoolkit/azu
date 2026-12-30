require "../data_browser"

module Azu
  module Components
    module Dashboard
      # The Browse section of the "Database" tab: the SQL editor, the declared tables and the rows of one. `database.js`
      # fills it: rows come from `<dashboard>/data` (`Dev::DataBrowser`), statements go to `<dashboard>/sql`
      # (`Dev::SQLBox`). The list of tables is drawn anew by a refresh; the rest is `data-keep`.
      module BrowseSection
        private abstract def provider : DashboardDataProvider

        private def render_browse : Nil
          unless provider.sql_playground?
            card "Browse", "database" do
              empty_state "No database to browse", "Attach one with Azu::CQL.schema or Azu::CQL.attach. In an app that has one, config.database.playground is off.", "database"
            end
            return
          end

          tables = provider.database_tables
          div(id: "azd-sql-box", class: "azd-sql-box", data_keep: nil) { render_sql_editor }
          div class: "azd-browse" do
            render_table_list(tables)
            div id: "azd-browse-main", class: "azd-browse-main", data_keep: nil do
              render_rows_card unless tables.empty?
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

        private def render_rows_card : Nil
          card "Rows", "list", meta: "read-only" do
            div id: "azd-rows", class: "azd-rows" do
              empty_state "Choose a table", "Its rows appear here, a page at a time, to sort, filter and follow along foreign keys.", "database"
            end
          end
        end

        private def render_sql_editor : Nil
          card "SQL editor", "terminal", meta: "read-only, rolled back, development only" do
            div class: "azd-sql" do
              label "SQL statement", for: "azd-sql", class: "azd-sr"
              div id: "azd-editor", class: "azd-editor azd-mono" do
                div class: "azd-editor-lines", aria_hidden: "true"
                div class: "azd-editor-body" do
                  pre class: "azd-editor-paint", aria_hidden: "true"
                  textarea id: "azd-sql", rows: "4", wrap: "off", spellcheck: "false", autocomplete: "off", autocapitalize: "off",
                    aria_autocomplete: "list", aria_controls: "azd-sql-suggest", aria_describedby: "azd-sql-check", aria_keyshortcuts: "Control+Enter Meta+Enter" do
                    text "SELECT 1"
                  end
                  tag "ul", id: "azd-sql-suggest", class: "azd-suggest", role: "listbox", aria_label: "Suggestions", hidden: nil
                end
              end
              div id: "azd-sql-check", class: "azd-sql-check", role: "status"
              div class: "azd-sql-actions" do
                button type: "button", class: "azd-btn azd-btn-primary", data_action: "sql-run", data_mode: "run" do
                  icon "play"
                  text "Run"
                end
                button "Explain", type: "button", class: "azd-btn", data_action: "sql-run", data_mode: "explain"
                button "Explain analyze", type: "button", class: "azd-btn", data_action: "sql-run", data_mode: "explain_analyze"
                render_history "azd-sql-history", "Recent statements"
              end
              div id: "azd-sql-result", class: "azd-sql-result", aria_live: "polite"
            end
          end
        end
      end
    end
  end
end
