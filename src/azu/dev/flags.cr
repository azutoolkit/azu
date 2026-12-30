require "../instrumentation"

module Azu
  module Dev
    # Creates a feature flag from the dashboard: defined in the running app at once, and as a line in
    # `src/initializers/features.cr`, so that it is there after a restart and goes through review like other code.
    class Flags
      FILE        = "src/initializers/features.cr"
      NAME        = /\A[a-z][a-z0-9_]{0,62}\z/
      DESCRIPTION = 200

      class Refused < Exception
      end

      @@lock = Mutex.new

      def initialize(@dir : String = Dir.current, @control : Instrumentation::FeatureControl? = Instrumentation.feature_control)
      end

      # Answers what happened, for the person who asked.
      def create(name : String, default : Bool = false, percentage : Int32? = nil, description : String? = nil) : String
        description = description.try(&.strip).presence
        check!(name, percentage, description)
        line = Flags.line(name, default, percentage, description)
        saved = @@lock.synchronize { append(name, line) }
        control = @control
        control.try(&.define(name, default, percentage, description))
        return "#{name} is defined, and in #{FILE}" if control && saved
        return "#{name} is in #{FILE}: it is there once the app is built again" if saved
        raise Refused.new("There is no #{File.dirname(FILE)} here, and the app does not load azu/features. Require it and add: #{line}") unless control
        "#{name} is defined until the app restarts: there is no #{File.dirname(FILE)} here. To keep it, add: #{line}"
      end

      # The definition as Crystal source; the description is a literal, whatever is in it.
      def self.line(name : String, default : Bool, percentage : Int32?, description : String?) : String
        String.build do |io|
          io << "Azu::Features.define :" << name
          io << ", default: true" if default
          io << ", percentage: " << percentage if percentage
          io << ", description: " << description.inspect if description
        end
      end

      private def check!(name : String, percentage : Int32?, description : String?) : Nil
        raise Refused.new("A flag is named with lower case letters, digits and underscores, starting with a letter, such as new_checkout") unless name.matches?(NAME)
        raise Refused.new("#{name} is already defined") if Instrumentation.feature_flags.try(&.call.any? { |flag| flag.name == name })
        raise Refused.new("A rollout is 0 to 100 percent") if percentage && !(0..100).includes?(percentage)
        raise Refused.new("A description has at most #{DESCRIPTION} characters") if description && description.size > DESCRIPTION
      end

      # False when the project has no place for initializers.
      private def append(name : String, line : String) : Bool
        path = File.join(@dir, FILE)
        return false unless Dir.exists?(File.dirname(path))
        source = File.file?(path) ? File.read(path) : "# Feature flags: https://azutoolkit.org/docs/azu/reference/api/features\nrequire \"azu/features\"\n"
        raise Refused.new("#{name} is already defined in #{FILE}") if source.matches?(/^[^#\n]*\bdefine\s*\(?\s*:#{name}\b/m)
        File.write(path, "#{source.rstrip}\n#{line}\n")
        true
      rescue ex : File::Error
        raise Refused.new("#{FILE} cannot be written: #{ex.os_error.try(&.message) || "no permission"}")
      end
    end
  end
end
