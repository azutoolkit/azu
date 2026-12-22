require "../../instrumentation"

module Azu
  module Components
    module Dashboard
      # "Features" tab: the feature flags of `azu/features` and what decides each one right now. Read-only: a
      # flag is switched from code or a console (`Azu::Features.enable`), since a switch in a shared store
      # reaches every node that reads it.
      module FeaturesSection
        # Nil while the app does not load `azu/features`.
        private def feature_flags : Array(Instrumentation::FeatureFlag)?
          Instrumentation.feature_flags.try(&.call)
        end

        private def render_features : Nil
          flags = feature_flags
          card "Feature flags", "config", meta: flags.try { |list| features_summary(list) unless list.empty? } do
            if flags.nil?
              empty_state "Feature flags are not loaded", "Require azu/features and define a flag with Azu::Features.define to see it here.", "config"
            elsif flags.empty?
              empty_state "No feature flags defined", "Define one with Azu::Features.define :name, description: \"...\".", "config"
            else
              data_table "Feature flags", ["Flag", "State", "Decided by", "Rollout", "Default", "Scoped switches", "Description"] do
                flags.sort_by(&.name).each { |flag| render_flag_row(flag) }
              end
            end
          end
        end

        private def features_summary(flags : Array(Instrumentation::FeatureFlag)) : String
          "#{flags.count(&.active)} of #{flags.size} on"
        end

        private def render_flag_row(flag : Instrumentation::FeatureFlag) : Nil
          tr data_filter: "#{flag.name} #{flag.source} #{flag.description}" do
            td flag.name, class: "azd-mono", title: "FEATURE_#{flag.name.upcase}"
            td { badge flag.active ? Status::Good : Status::Idle, flag.active ? "on" : "off" }
            td flag.source
            td flag.percentage.try { |percentage| "#{percentage}%" } || "", class: "azd-num"
            td flag.default ? "on" : "off"
            td flag.scoped.zero? ? "" : flag.scoped.to_s, class: "azd-num"
            td flag.description || "", class: "azd-wrap"
          end
        end
      end
    end
  end
end
