require "../cql_runner"
require "./editor"

module Azu
  module Components
    module Dashboard
      # "CQL Runner" tab: `dashboard.js` posts the snippet to `<dashboard>/cql` (`Dev::CQLRunner`).
      module CQLSection
        include Editor

        CQL_HINT = "User.where(name: \"Ada\").all"

        private def render_cql : Nil
          card "CQL Runner", "terminal", meta: "each run compiles a small program: allow it some seconds" do
            if reason = Dev::CQLRunner.unavailable
              empty_state "The CQL runner is not available", reason, "terminal"
            else
              render_cql_form
            end
          end
        end

        private def render_cql_form : Nil
          div id: "azd-cql", class: "azd-sql", data_keep: nil do
            label "CQL expression", for: "azd-cql-code", class: "azd-sr"
            textarea id: "azd-cql-code", class: "azd-sql-editor azd-mono", rows: "7", spellcheck: "false", autocomplete: "off",
              placeholder: CQL_HINT
            div class: "azd-sql-actions" do
              button type: "button", class: "azd-btn azd-btn-primary", data_action: "cql-run", data_mode: "run", aria_keyshortcuts: "Control+Enter Meta+Enter" do
                icon "play"
                text "Run"
              end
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
