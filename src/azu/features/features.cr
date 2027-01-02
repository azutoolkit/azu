# Feature flags: `require "azu/features"`.
#
#   Azu::Features.define :new_checkout, description: "The one-page checkout"
#   Azu::Features.define :beta_search, percentage: 10
#
#   Azu::Features.active?(:new_checkout)                 # => false
#   Azu::Features.enable(:new_checkout, for: user.id)
#   Azu::Features.active?(:new_checkout, for: user.id)   # => true
#
# A flag is decided by, in order: `FEATURE_<NAME>` in the environment, what was switched at runtime (kept in
# the store: memory, or Redis for every node), and its definition.
require "json"
require "digest/crc32"
require "../../azu"
require "./store"
require "./registry"
require "./endpoint"

module Azu
  module Features
    class Error < Exception
    end

    # The flag was never defined: a typo, or a definition that was removed while a check stayed.
    class UnknownFeature < Error
      def initialize(name : String)
        super("No feature named #{name}: define it with `Azu::Features.define :#{name}`")
      end
    end

    alias Scope = (String | Int64 | Int32)?

    def self.registry : Registry
      Azu.current_config.features
    end

    def self.define(name : Symbol | String, *, default : Bool = false, percentage : Int32? = nil, description : String? = nil) : Definition
      registry.define(name, default: default, percentage: percentage, description: description)
    end

    def self.active?(name : Symbol | String, *, for scope : Scope = nil) : Bool
      registry.active?(name, scope)
    end

    def self.enable(name : Symbol | String, *, for scope : Scope = nil) : Nil
      registry.switch(name, true, scope)
    end

    def self.disable(name : Symbol | String, *, for scope : Scope = nil) : Nil
      registry.switch(name, false, scope)
    end

    # Turns the flag on for *percentage* of the scopes it is asked about.
    def self.rollout(name : Symbol | String, percentage : Int32) : Nil
      registry.rollout(name, percentage)
    end

    # Forgets what was switched at runtime: the flag is its definition again.
    def self.reset(name : Symbol | String) : Nil
      registry.reset(name)
    end

    def self.definitions : Array(Definition)
      registry.definitions
    end

    # Runs the block with the flag forced on or off, whatever the environment and the store say. For specs.
    def self.with(name : Symbol | String, enabled : Bool = true, &)
      registry.with(name, enabled) { yield }
    end

    private def self.register : Nil
      function = Crinja.function({name: "", for: nil}, :feature) do
        scope = arguments["for"]
        Features.active?(arguments["name"].to_s, for: scope.none? ? nil : scope.to_s)
      end
      Helpers::Registry.register_function(:feature, function)
    end

    register
    Instrumentation.feature_flags = -> { registry.flags }

    private class Control < Instrumentation::FeatureControl
      def define(name : String, default : Bool, percentage : Int32?, description : String?) : Nil
        Features.define(name, default: default, percentage: percentage, description: description)
      end

      def switch(name : String, enabled : Bool?) : Nil
        enabled.nil? ? Features.reset(name) : Features.registry.switch(name, enabled)
      end

      def refresh(name : String) : Nil
        Features.registry.store.refresh(name)
      end

      def shared? : Bool
        !Features.registry.store.is_a?(Store::Memory)
      end
    end

    Instrumentation.feature_control = Control.new
  end

  class Configuration
    getter features : Features::Registry = Features::Registry.new

    # A `FEATURE_<NAME>` that is not a boolean stops the boot, not the first request that asks.
    def check_boot : Nil
      previous_def
      features.check_environment!
    rescue ex : Env::InvalidError
      raise BootError.new(ex.message.to_s)
    end
  end
end
