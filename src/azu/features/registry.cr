module Azu
  module Features
    record Definition, name : String, default : Bool, percentage : Int32?, description : String? do
      # The variable that overrides the flag: `FEATURE_NEW_CHECKOUT` for `new_checkout`.
      def variable : String
        "FEATURE_#{name.upcase}"
      end
    end

    # `config.features`: an app's flags and where their runtime switches live.
    class Registry
      NAME = /\A[a-z][a-z0-9_]{0,62}\z/

      property store : Store = Store::Memory.new

      @definitions = {} of String => Definition
      @forced = {} of String => Bool
      @lock = Mutex.new

      def define(name : Symbol | String, *, default : Bool = false, percentage : Int32? = nil, description : String? = nil) : Definition
        name = name.to_s
        raise ArgumentError.new("#{name.inspect} is not a feature name: lower case letters, digits and underscores, starting with a letter") unless name.matches?(NAME)
        check_percentage(percentage) if percentage
        definition = Definition.new(name, default, percentage, description)
        @lock.synchronize { @definitions[name] = definition }
        definition
      end

      def definitions : Array(Definition)
        @lock.synchronize { @definitions.values }
      end

      def definition(name : Symbol | String) : Definition
        @lock.synchronize { @definitions[name.to_s]? } || raise UnknownFeature.new(name.to_s)
      end

      def active?(name : Symbol | String, scope : Scope = nil) : Bool
        definition = definition(name)
        forced = @lock.synchronize { @forced[definition.name]? }
        return forced unless forced.nil?
        return Env.bool(definition.variable) if Env.fetch?(definition.variable)

        scope = scope.try(&.to_s)
        state = store.get(definition.name)
        decided = Registry.decided(state, scope)
        return decided unless decided.nil?

        percentage = state.try(&.percentage) || definition.percentage
        return definition.default unless percentage
        scope ? Registry.bucket(definition.name, scope) < percentage : false
      end

      # What the runtime switches say: the scope's own switch first, then the flag's. Nil when neither is set.
      protected def self.decided(state : State?, scope : String?) : Bool?
        return unless state
        scoped = scope ? state.scopes[scope]? : nil
        scoped.nil? ? state.enabled : scoped
      end

      # 0...100, the same for a flag and a scope on every node and after every restart.
      def self.bucket(name : String, scope : String) : Int32
        (Digest::CRC32.checksum("#{name}:#{scope}") % 100).to_i
      end

      def switch(name : Symbol | String, enabled : Bool, scope : Scope = nil) : Nil
        name = definition(name).name
        store.put(name, (store.get(name) || State.new).switched(enabled, scope.try(&.to_s)))
      end

      def rollout(name : Symbol | String, percentage : Int32) : Nil
        check_percentage(percentage)
        name = definition(name).name
        store.put(name, (store.get(name) || State.new).rolled_out(percentage))
      end

      def reset(name : Symbol | String) : Nil
        store.delete(definition(name).name)
      end

      def with(name : Symbol | String, enabled : Bool, &)
        name = definition(name).name
        previous = @lock.synchronize { @forced[name]?.tap { @forced[name] = enabled } }
        begin
          yield
        ensure
          @lock.synchronize { previous.nil? ? @forced.delete(name) : (@forced[name] = previous) }
        end
      end

      # Every flag as a development tool shows it (`Instrumentation::FeatureFlag`).
      def flags : Array(Instrumentation::FeatureFlag)
        definitions.map do |definition|
          state = Env.fetch?(definition.variable) ? nil : store.get(definition.name)
          Instrumentation::FeatureFlag.new(definition.name, definition.description, definition.default,
            state.try(&.percentage) || definition.percentage, source(definition, state), active?(definition.name),
            state.try(&.scopes.size) || 0)
        end
      end

      private def source(definition : Definition, state : State?) : String
        if Env.fetch?(definition.variable)
          "environment"
        elsif state && !state.enabled.nil?
          "switch"
        elsif state.try(&.percentage) || definition.percentage
          "rollout"
        else
          "default"
        end
      end

      def check_environment! : Nil
        definitions.each { |definition| Env.bool(definition.variable) if Env.fetch?(definition.variable) }
      end

      private def check_percentage(percentage : Int32) : Nil
        raise ArgumentError.new("A rollout percentage is 0 to 100, not #{percentage}") unless (0..100).includes?(percentage)
      end
    end
  end
end
