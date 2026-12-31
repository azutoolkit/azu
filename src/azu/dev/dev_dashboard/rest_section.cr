require "./data_provider"
require "./editor"

module Azu
  module Components
    module Dashboard
      # "REST Client" tab, run by `rest.js`. The browser sends the request itself, to this app only, so it goes through
      # the real handler chain; the server only renders the form and hands out a CSRF token (`<dashboard>/csrf.json`).
      module RestSection
        include Editor

        REST_METHODS = %w[GET POST PUT PATCH DELETE HEAD OPTIONS]
        REST_PARTS   = {"params" => "Params", "body" => "Body", "headers" => "Headers", "who" => "Sign in"}
        REST_TYPES   = {"json" => "JSON", "form" => "Form", "text" => "Text"}
        REST_HEADERS = %w[Accept Accept-Language Authorization Cache-Control Content-Type If-Modified-Since If-None-Match Idempotency-Key Prefer Range X-Request-ID]

        private abstract def provider : DashboardDataProvider

        private def render_rest : Nil
          div class: "azd-rest" do
            card "Routes", "routes" do
              render_rest_routes
            end
            div id: "azd-rest-form", class: "azd-rest-main", data_keep: nil do
              card "Request", "send", meta: "sent by this browser, to this app only" do
                render_rest_request
              end
              card "Response", "terminal" do
                div id: "azd-rest-result", class: "azd-sql-result", aria_live: "polite" do
                  empty_state "No request yet", "Pick a route, look over what was filled in, and press Send.", "send"
                end
              end
            end
          end
        end

        private def render_rest_routes : Nil
          input id: "azd-rest-filter", type: "search", class: "azd-input", data_keep: nil, placeholder: "Filter routes", autocomplete: "off", spellcheck: "false", aria_label: "Filter routes and recent requests"
          div class: "azd-rest-list" do
            h4 "Recent", id: "azd-rest-recent-title", hidden: nil
            div id: "azd-rest-recent"
            h4 "All routes"
            div id: "azd-rest-routes" do
              rest_routes.each { |method, path| render_rest_route method, path }
            end
            paragraph "Nothing matches", id: "azd-rest-none", class: "azd-muted", hidden: nil
          end
        end

        private def rest_routes : Array({String, String})
          routes = provider.routes.map { |route| {route["method"].to_s, route["path"].to_s} }
          routes.select! { |method, _| REST_METHODS.includes?(method) }
          routes.sort_by! { |method, path| {path, REST_METHODS.index!(method)} }
        end

        private def render_rest_route(method : String, path : String) : Nil
          button type: "button", class: "azd-rest-route", title: "#{method} #{path}", data_action: "rest-route",
            data_verb: method, data_path: path, data_find: "#{method} #{path}".downcase do
            span method, class: "azd-rest-verb v-#{Widgets::VERBS.includes?(method) ? method.downcase : "other"}"
            span path, class: "azd-rest-path"
          end
        end

        private def render_rest_request : Nil
          render_rest_line
          div class: "azd-rest-tools" do
            div class: "azd-seg", role: "group", aria_label: "Parts of the request" do
              REST_PARTS.each do |part, name|
                button type: "button", class: "azd-seg-btn", data_action: "rest-part", data_part: part, aria_pressed: "false" do
                  text name
                  span "", class: "azd-count", data_count: part
                end
              end
            end
          end
          div class: "azd-rest-part", data_rest_part: "params" do
            div id: "azd-rest-params", class: "azd-rest-params"
            div id: "azd-rest-query", class: "azd-rest-rows", role: "group", aria_label: "Query"
          end
          div(class: "azd-rest-part", data_rest_part: "body") { render_rest_body }
          div(class: "azd-rest-part", data_rest_part: "headers") { render_rest_headers }
          div(class: "azd-rest-part", data_rest_part: "who") { render_rest_sign_in }
        end

        private def render_rest_line : Nil
          div class: "azd-rest-line" do
            tag "select", id: "azd-rest-method", class: "azd-rest-method", aria_label: "Method" do
              REST_METHODS.each { |verb| option verb, value: verb }
            end
            input id: "azd-rest-path", type: "text", class: "azd-mono", value: "/", autocomplete: "off", spellcheck: "false", aria_label: "Path"
            button type: "button", class: "azd-btn azd-btn-primary", data_action: "rest-send", title: "Ctrl+Enter", aria_keyshortcuts: "Control+Enter Meta+Enter" do
              icon "send"
              text "Send"
            end
            button "Stop", type: "button", class: "azd-btn", data_action: "rest-stop", hidden: nil
          end
          div class: "azd-rest-address" do
            span "", id: "azd-rest-url", class: "azd-mono"
            icon_button "Copy as curl", "copy", "rest-curl"
            tag "select", id: "azd-rest-example", class: "azd-input", aria_label: "Example requests", hidden: nil do
              option "Examples", value: ""
            end
          end
        end

        private def render_rest_body : Nil
          div class: "azd-rest-tools" do
            tag "select", id: "azd-rest-type", class: "azd-input", aria_label: "Type of the body" do
              REST_TYPES.each { |type, name| option name, value: type }
            end
            button "Format", type: "button", class: "azd-btn", data_action: "rest-format", title: "Indent the JSON"
            span "", id: "azd-rest-no-body", class: "azd-muted", hidden: nil
          end
          render_editor "azd-rest-body", "Body", "Control+Enter Meta+Enter", placeholder: "{\"name\": \"Ada\"}"
        end

        private def render_rest_headers : Nil
          div id: "azd-rest-headers", class: "azd-rest-rows", role: "group", aria_label: "Headers"
          tag "datalist", id: "azd-rest-header-names" do
            REST_HEADERS.each { |name| option "", value: name }
          end
          div class: "azd-rest-tools" do
            rest_check "cookies", "Send cookies", true
            rest_check "csrf", "Send CSRF token", true if Handler::CSRF.in_use?
          end
        end

        # Who the request is from (`Dev::SignIn`); a route that is picked fills in what it needs.
        private def render_rest_sign_in : Nil
          rest_check "signed", "Signed in as", true
          div class: "azd-rest-who" do
            rest_text "name", "Name", Dev::SignIn::NOBODY
            rest_text "roles", "Roles", "admin editor"
            rest_text "scopes", "Scopes", "orders:read"
          end
          rest_check "mfa", "Signed in with a second factor"
          paragraph "", id: "azd-rest-access", class: "azd-muted", hidden: nil
        end

        private def rest_text(name : String, title : String, hint : String) : Nil
          label do
            span title
            input id: "azd-rest-#{name}", type: "text", class: "azd-input", placeholder: hint, autocomplete: "off", spellcheck: "false"
          end
        end

        private def rest_check(name : String, title : String, checked : Bool = false) : Nil
          label class: "azd-check" do
            if checked
              input id: "azd-rest-#{name}", type: "checkbox", checked: "checked"
            else
              input id: "azd-rest-#{name}", type: "checkbox"
            end
            text title
          end
        end
      end
    end
  end
end
