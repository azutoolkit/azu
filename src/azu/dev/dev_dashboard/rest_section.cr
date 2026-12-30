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
            div id: "azd-rest", class: "azd-rest", data_keep: nil do
              render_rest_line
              div id: "azd-rest-params", class: "azd-rest-params"
              div class: "azd-rest-sides" do
                div class: "azd-rest-request" do
                  render_rest_sign_in
                  render_rest_parts
                end
                div id: "azd-rest-result", class: "azd-sql-result", aria_live: "polite" do
                  paragraph "Pick a route and press Send. The answer is shown here.", class: "azd-muted"
                end
              end
            end
          end
        end

        private def render_rest_line : Nil
          div class: "azd-rest-line" do
            tag "select", id: "azd-rest-route", class: "azd-input", aria_label: "Registered route" do
              option "Choose a route", value: ""
              provider.routes.each do |route|
                next unless REST_METHODS.includes?(route["method"])
                option "#{route["method"]} #{route["path"]}", value: "#{route["method"]} #{route["path"]}"
              end
            end
            tag "select", id: "azd-rest-method", class: "azd-input", aria_label: "Method" do
              REST_METHODS.each { |verb| option verb, value: verb }
            end
            input id: "azd-rest-path", type: "text", class: "azd-input azd-mono", value: "/", autocomplete: "off", spellcheck: "false", aria_label: "Path"
            button type: "button", class: "azd-btn azd-btn-primary", data_action: "rest-send" do
              icon "send"
              text "Send"
            end
            button "Stop", type: "button", class: "azd-btn", data_action: "rest-stop", disabled: "disabled"
            icon_button "Copy as curl", "copy", "rest-curl"
          end
        end

        # Who the request is from (`Dev::SignIn`); a route that is picked fills in what it needs.
        private def render_rest_sign_in : Nil
          tag "fieldset", class: "azd-rest-who" do
            label class: "azd-check" do
              input id: "azd-rest-signed", type: "checkbox", checked: "checked"
              text "Signed in as"
            end
            input id: "azd-rest-name", type: "text", class: "azd-input", placeholder: Dev::SignIn::NOBODY, autocomplete: "off", spellcheck: "false", aria_label: "Name of the person"
            input id: "azd-rest-roles", type: "text", class: "azd-input azd-mono", placeholder: "roles", autocomplete: "off", spellcheck: "false", aria_label: "Roles, separated by spaces"
            input id: "azd-rest-scopes", type: "text", class: "azd-input azd-mono", placeholder: "scopes", autocomplete: "off", spellcheck: "false", aria_label: "Scopes, separated by spaces"
            label class: "azd-check" do
              input id: "azd-rest-mfa", type: "checkbox"
              text "MFA"
            end
            paragraph "", id: "azd-rest-access", class: "azd-muted", hidden: nil
          end
        end

        private def render_rest_parts : Nil
          div class: "azd-rest-tools" do
            div class: "azd-seg", role: "group", aria_label: "Parts of the request" do
              {"body" => "Body", "query" => "Query", "headers" => "Headers"}.each do |part, name|
                button name, type: "button", class: "azd-seg-btn", data_action: "rest-part", data_part: part, aria_pressed: (part == "body").to_s
              end
            end
            tag "select", id: "azd-rest-example", class: "azd-input", aria_label: "Example requests", disabled: "disabled" do
              option "Examples", value: ""
            end
          end
          render_rest_field "body", "Body", "{\"name\": \"Ada\"}"
          render_rest_field "query", "Query, one name=value per line", "page=1", hidden: true
          render_rest_field "headers", "Headers, one Name: value per line", "Accept: application/json", hidden: true
          div class: "azd-rest-tools" do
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

        private def render_rest_field(part : String, title : String, hint : String, hidden : Bool = false) : Nil
          classes = hidden ? "azd-sql-editor azd-mono is-off" : "azd-sql-editor azd-mono"
          textarea "", id: "azd-rest-#{part}", class: classes, data_rest_part: part, rows: "9", placeholder: hint, aria_label: title, spellcheck: "false", autocomplete: "off"
        end
      end
    end
  end
end
