require "../cql_runner"
require "./editor"

module Azu
  module Components
    module Dashboard
      # "CQL Runner" tab: `cql.js` posts the snippet to `<dashboard>/cql` (`Dev::CQLRunner`).
      module CQLSection
        include Editor

        CQL_HINT = "User.where(name: \"Ada\").all"

        private abstract def provider : DashboardDataProvider

        private def render_cql : Nil
          card "CQL Runner", "terminal", meta: "each run compiles a small program: allow it some seconds" do
            if reason = Dev::CQLRunner.unavailable
              empty_state "The CQL runner is not available", reason, "terminal"
            else
              render_cql_form
            end
          end
        end

        # `data-models` is what the script knows of the app: names and types, no values. A refresh brings it anew, and
        # leaves the form as it is.
        private def render_cql_form : Nil
          div id: "azd-cql-models", hidden: nil, data_models: provider.database_models.to_json
          div id: "azd-cql", class: "azd-sql", data_keep: nil do
            render_editor "azd-cql-code", "CQL expression", "Control+Enter Meta+Enter Control+Shift+Enter Meta+Shift+Enter", placeholder: CQL_HINT
            div class: "azd-sql-actions" do
              button type: "button", class: "azd-btn azd-btn-primary", data_action: "cql-run", data_mode: "run", aria_keyshortcuts: "Control+Enter Meta+Enter" do
                icon "play"
                text "Run"
              end
              button "Check", type: "button", class: "azd-btn", data_action: "cql-check", title: "Compile it, names and types included, and run nothing"
              button "Explain", type: "button", class: "azd-btn", data_action: "cql-run", data_mode: "explain"
              button "Explain analyze", type: "button", class: "azd-btn", data_action: "cql-run", data_mode: "explain_analyze"
              label class: "azd-check" do
                input id: "azd-cql-commit", type: "checkbox"
                text "Commit changes"
              end
              render_history "azd-cql-history", "Recent snippets"
            end
            div id: "azd-cql-result", class: "azd-sql-result", aria_live: "polite"
          end
        end
      end
    end
  end
end
