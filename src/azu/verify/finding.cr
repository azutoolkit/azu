module Azu
  module Verify
    enum Severity
      Warning
      Error

      def to_json(json : JSON::Builder) : Nil
        json.string(to_s.downcase)
      end
    end

    # One thing a check found. `subject` names what it is about: a run (`deploy`), a step (`deploy/ship`) or a route
    # (`POST /posts`); `handler` is the endpoint's type name for a route. `exempt` holds the reason when a
    # `Verify.exempt` or an `Azu::Verify::Exempt` annotation mutes it.
    record Finding, check : String, subject : String, message : String, severity : Severity,
      handler : String? = nil, exempt : String? = nil do
      include JSON::Serializable

      def self.of(check : String, subject : String, message : String, handler : String? = nil) : self
        new(check, subject, message, CHECKS[check]? || Severity::Error, handler)
      end

      # True when this finding fails `azu verify`: an error nothing exempted.
      def failing? : Bool
        severity.error? && exempt.nil?
      end

      def exempted(because : String) : self
        copy_with(exempt: because)
      end

      # One line for a person.
      def line : String
        mark = exempt ? "exempt " : (severity.error? ? "error  " : "warning")
        text = "#{mark} #{check} #{subject}: #{message}"
        exempt.try { |reason| text += " (#{reason})" }
        text
      end
    end

    # A muted check: `subject` is matched against a finding's subject and its endpoint's type name, `*` matching
    # any characters.
    record Exemption, check : String, subject : String, because : String do
      def covers?(finding : Finding) : Bool
        matches?(finding.subject) || finding.handler.try { |name| matches?(name) } || false
      end

      private def matches?(text : String) : Bool
        pattern = Regex.new("\\A" + subject.split('*').map { |part| Regex.escape(part) }.join(".*") + "\\z")
        pattern.matches?(text)
      end
    end
  end
end
