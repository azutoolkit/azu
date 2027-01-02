require "../../instrumentation"

module Azu
  module Components
    module Dashboard
      # "Features" tab: the feature flags of `azu/features` and what decides each one right now. New ones are written to
      # the app's source (`Dev::Flags`); a switch goes to the store the app uses, as `Azu::Features.enable` does.
      module FeaturesSection
        # Whether the page is for somebody on another machine, who gets no tool.
        private abstract def remote? : Bool
        private abstract def edits?(kind : String) : Bool

        # Nil while the app does not load `azu/features`.
        private def feature_flags : Array(Instrumentation::FeatureFlag)?
          Instrumentation.feature_flags.try(&.call)
        end

        private def render_features : Nil
          flags = feature_flags
          card "Feature flags", "flag", flags.try { |list| features_summary(list) unless list.empty? }, remote? ? nil : -> { render_new_flag } do
            if flags.nil?
              empty_state "Feature flags are not loaded", "New flag writes src/initializers/features.cr, which loads azu/features.", "config"
            elsif flags.empty?
              empty_state "No feature flags defined", "New flag defines one here and in src/initializers/features.cr.", "config"
            else
              data_table "Feature flags", ["Flag", "State", "Decided by", "Default", "Rollout", "Scoped switches"], numbers: ["Rollout", "Scoped switches"] do
                flags.sort_by(&.name).each { |flag| render_flag_row(flag) }
              end
            end
          end
        end

        private def render_new_flag : Nil
          button type: "button", class: "azd-btn azd-btn-primary", data_action: "flag-new" do
            icon "plus"
            text "New flag"
          end
        end

        private def render_flag_switches(flag : Instrumentation::FeatureFlag) : Nil
          if flag.source == "environment"
            span "set by FEATURE_#{flag.name.upcase}", class: "azd-muted"
            text " "
            badge flag.active ? Status::Good : Status::Idle, flag.active ? "on" : "off"
            return
          end
          return badge(flag.active ? Status::Good : Status::Idle, flag.active ? "on" : "off") unless edits?("flags")
          wanted = flag.active ? "off" : "on"
          button type: "button", class: "azd-switch", data_action: "flag-switch", data_name: flag.name, data_to: wanted, aria_label: "Turn #{flag.name} #{wanted}" do
            text flag.active ? "on" : "off"
            span class: "azd-switch-track", aria_hidden: "true"
          end
          if flag.source == "switch"
            button "Reset", type: "button", class: "azd-link", data_action: "flag-switch", data_name: flag.name, data_to: "reset", aria_label: "Reset #{flag.name}"
          end
        end

        # Outside what a refresh draws anew, like the drawer.
        private def render_flag_dialog : Nil
          dialog id: "azd-flag", class: "azd-dialog", aria_labelledby: "azd-flag-title" do
            tag "form", class: "azd-form", data_form: "flag" do
              h2 "New feature flag", id: "azd-flag-title"
              form_field("Name", "Lower case letters, digits and underscores") do
                input name: "name", class: "azd-input azd-mono", required: "", pattern: "[a-z][a-z0-9_]{0,62}", placeholder: "new_checkout", autocomplete: "off", spellcheck: "false"
              end
              form_field("Description", "What it turns on") do
                input name: "description", class: "azd-input", maxlength: Dev::Flags::DESCRIPTION.to_s, autocomplete: "off"
              end
              form_field("Rollout", "Percent of the accounts it is asked about; empty for none") do
                input name: "percentage", type: "number", min: "0", max: "100", class: "azd-input"
              end
              label class: "azd-check" do
                input name: "default", type: "checkbox"
                text "On by default"
              end
              paragraph "Written to src/initializers/features.cr.", class: "azd-muted"
              render_dialog_actions "Create flag"
            end
          end
        end

        private def features_summary(flags : Array(Instrumentation::FeatureFlag)) : String
          "#{flags.count(&.active)} of #{flags.size} on"
        end

        private def render_flag_row(flag : Instrumentation::FeatureFlag) : Nil
          tr data_filter: "#{flag.name} #{flag.source} #{flag.description}" do
            td class: "azd-wrap", title: "FEATURE_#{flag.name.upcase}" do
              strong flag.name, class: "azd-mono"
              flag.description.try { |about| paragraph about, class: "azd-muted" }
            end
            td(class: "azd-flag-state") { render_flag_switches(flag) }
            td flag.source
            td flag.default ? "on" : "off"
            td flag.percentage.try { |percentage| "#{percentage}%" } || "", class: "azd-num"
            td flag.scoped.zero? ? "" : flag.scoped.to_s, class: "azd-num"
          end
        end
      end
    end
  end
end
