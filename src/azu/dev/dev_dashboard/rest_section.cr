require "./data_provider"

module Azu
  module Components
    module Dashboard
      # "REST Client" tab. The browser sends the request itself, to this app only, so it goes through the real
      # handler chain; the server only renders the form and hands out a CSRF token (`<dashboard>/csrf.json`).
      module RestSection
        REST_METHODS = %w[GET POST PUT PATCH DELETE HEAD OPTIONS]

        private abstract def provider : DashboardDataProvider

        private def render_rest : Nil
          card "REST Client", "send", meta: "sent by this browser, to this app only" do
            div id: "azd-rest", class: "azd-sql", data_keep: nil do
              render_rest_target
              div class: "azd-rest-fields" do
                render_rest_field "azd-rest-query", "Query, one name=value per line", "page=1"
                render_rest_field "azd-rest-headers", "Headers, one Name: value per line", "Authorization: Bearer ...", "Accept: application/json"
              end
              render_rest_field "azd-rest-body", "Body", "{\"name\": \"Ada\"}", rows: "6"
              render_rest_actions
              div id: "azd-rest-result", class: "azd-sql-result", aria_live: "polite"
            end
          end
        end

        private def render_rest_target : Nil
          routes = provider.routes.select { |route| REST_METHODS.includes?(route["method"]) }
          label "Registered route", for: "azd-rest-route", class: "azd-sr"
          tag "select", id: "azd-rest-route", class: "azd-input" do
            option "Choose a registered route", value: ""
            routes.each do |route|
              option "#{route["method"]} #{route["path"]}", value: "#{route["method"]} #{route["path"]}"
            end
          end
          div class: "azd-rest-line" do
            label "Method", for: "azd-rest-method", class: "azd-sr"
            tag "select", id: "azd-rest-method", class: "azd-input" do
              REST_METHODS.each { |verb| option verb, value: verb }
            end
            label "Path", for: "azd-rest-path", class: "azd-sr"
            input id: "azd-rest-path", type: "text", class: "azd-input azd-mono", value: "/", autocomplete: "off", spellcheck: "false"
          end
          div id: "azd-rest-params", class: "azd-rest-fields"
        end

        private def render_rest_field(id : String, title : String, hint : String, value : String = "", rows : String = "3") : Nil
          div class: "azd-rest-field" do
            label title, for: id
            textarea id: id, class: "azd-sql-editor azd-mono", rows: rows, placeholder: hint, spellcheck: "false", autocomplete: "off" do
              text value
            end
          end
        end

        private def render_rest_actions : Nil
          div class: "azd-sql-actions" do
            button type: "button", class: "azd-btn azd-btn-primary", data_action: "rest-send" do
              icon "send"
              text "Send"
            end
            button "Stop", type: "button", class: "azd-btn", data_action: "rest-stop", disabled: "disabled"
            button "Copy as curl", type: "button", class: "azd-btn", data_action: "rest-curl"
            label class: "azd-check" do
              input id: "azd-rest-cookies", type: "checkbox", checked: "checked"
              text "Send cookies"
            end
            if Handler::CSRF.in_use?
              label class: "azd-check" do
                input id: "azd-rest-csrf", type: "checkbox", checked: "checked"
                text "Send CSRF token"
              end
            end
            render_history "azd-rest-history", "Recent requests"
          end
        end
      end
    end
  end
end
