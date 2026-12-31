module Azu
  module Components
    module Dashboard
      # "Config" tab: the operational switches of the running app (server, template
      # hot reload, cache, performance monitoring, assets, i18n).
      #
      # Deliberately an allow-list of non-sensitive flags and numbers: no
      # environment dump, no TLS key/cert paths, no Redis URL or other connection
      # strings, no filesystem paths. The variables of the app are listed by name and origin (`Dev::Settings`); a value is
      # never in the page: `dashboard.js` asks for one at `<dashboard>/settings`, which answers this machine only.
      module ConfigSection
        # Whether the page is for somebody on another machine, who gets no tool.
        private abstract def remote? : Bool

        private def render_config : Nil
          config = Azu.current_config
          render_settings
          div class: "azd-pack" do
            render_server_config(config)
            render_templates_config(config)
            render_cache_config(config.cache_config)
            render_performance_config(config)
            render_assets_config(config)
          end
        end

        private def render_settings : Nil
          reader = Dev::Settings.new
          settings = reader.all
          card "Secrets and settings", "lock", "saved in the git-ignored .env files", remote? ? nil : -> { render_add_setting } do
            reader.problems.each { |problem| paragraph "Not read: #{problem}", class: "azd-sql-error" }
            if settings.empty?
              empty_state "Nothing is configured by variables", "What the .env files, .env.example, Azu.infrastructure and Azu::Env.require_at_boot name is listed here.", "config"
            else
              flag_list "settings", "Settings", settings.size, {"secret" => {"Secrets", settings.count(&.secret)}, "unset" => {"Not set", settings.count { |setting| !setting.set }}, "restart" => {"Need a restart", settings.count(&.restart)}} do
                data_table "Secrets and settings", ["Name", "Value", "From", "State", ""] do
                  settings.each { |setting| render_setting(setting) }
                end
              end
            end
          end
        end

        private def render_add_setting : Nil
          button type: "button", class: "azd-btn azd-btn-primary", data_action: "setting-edit", data_name: "" do
            icon "plus"
            text "Add a setting"
          end
        end

        private def render_setting(setting : Dev::Settings::Setting) : Nil
          flags = [setting.secret ? "secret" : nil, setting.set ? nil : "unset", setting.restart ? "restart" : nil].compact
          tr data_filter: "#{setting.name} #{setting.origin}", data_flags: flags.join(' ') do
            td setting.name, class: "azd-mono"
            td(class: "azd-mono") { setting.set ? span("••••••••", class: "azd-muted", aria_label: "hidden") : text("") }
            td setting.origin || ""
            td { render_setting_state(setting) }
            td class: "azd-row-tools" do
              next if remote?
              button "Show", type: "button", class: "azd-btn", data_action: "setting-show", data_name: setting.name, aria_label: "Show #{setting.name}" if setting.set
              button setting.set ? "Change" : "Set", type: "button", class: "azd-btn", data_action: "setting-edit", data_name: setting.name, aria_label: "#{setting.set ? "Change" : "Set"} #{setting.name}"
            end
          end
        end

        private def render_setting_state(setting : Dev::Settings::Setting) : Nil
          if setting.restart
            badge Status::Warn, setting.origin == "environment" ? "the shell's value wins" : "restart to use"
          elsif setting.set
            badge Status::Good, "set"
          else
            badge setting.required ? Status::Bad : Status::Idle, setting.required ? "required" : "not set"
          end
        end

        private def render_setting_dialog : Nil
          dialog id: "azd-setting", class: "azd-dialog", aria_labelledby: "azd-setting-title" do
            tag "form", class: "azd-form", data_form: "setting", autocomplete: "off" do
              h2 "Setting", id: "azd-setting-title"
              form_field("Name", "The environment variable") do
                input name: "name", class: "azd-input azd-mono", required: "", pattern: "[A-Za-z_][A-Za-z0-9_]*", placeholder: "API_KEY", autocomplete: "off", spellcheck: "false"
              end
              form_field("Value", "Saved in .env.local, or in .env when that has it now") do
                input name: "secret", type: "password", class: "azd-input azd-mono", autocomplete: "new-password", spellcheck: "false"
              end
              div class: "azd-toolbar" do
                button "Show", type: "button", class: "azd-btn", data_action: "setting-reveal", aria_pressed: "false"
                button "Save a random value", type: "button", class: "azd-btn", data_action: "setting-generate"
              end
              paragraph "The running app keeps the value it started with until it restarts.", class: "azd-muted"
              render_dialog_actions "Save"
            end
          end
        end

        private def render_server_config(config : Configuration) : Nil
          card "Server", "config" do
            facts do
              fact "Environment", config.env.to_s
              fact "Listen address", "#{config.host}:#{config.port}"
              fact("TLS") { flag config.tls? }
              fact("Port reuse") { flag config.port_reuse? }
            end
          end
        end

        private def render_templates_config(config : Configuration) : Nil
          card "Templates", "code" do
            facts do
              fact("Hot reload (HMR)") { flag config.template_hot_reload? }
            end
          end
        end

        private def render_cache_config(cache : Cache::Configuration) : Nil
          card "Cache", "cache" do
            facts do
              fact("Enabled") { flag cache.enabled? }
              fact "Store", cache.store
              fact "Max size", Format.number(cache.max_size)
              fact "Default TTL", "#{cache.default_ttl}s"
              fact "Key prefix", cache.key_prefix
            end
          end
        end

        private def render_performance_config(config : Configuration) : Nil
          card "Performance", "tracing" do
            facts do
              fact("Request monitoring") { flag config.performance_enabled? }
              fact("Profiler") { flag config.performance_profiling_enabled? }
              fact("Memory monitoring") { flag config.performance_memory_monitoring? }
            end
          end
        end

        private def render_assets_config(config : Configuration) : Nil
          card "Assets, uploads and i18n", "components" do
            facts do
              fact "Assets prefix", config.assets.prefix
              fact("Fingerprinting") { flag config.assets.fingerprint? }
              fact "Max upload size", Format.megabytes(config.upload.max_file_size)
              fact "Default locale", config.i18n.default_locale
            end
          end
        end

        # On/off state as a badge: enabled is green, disabled neutral.
        private def flag(enabled : Bool) : Nil
          enabled ? badge(Status::Good, "Enabled") : badge(Status::Idle, "Disabled")
        end
      end
    end
  end
end
