require "json"
require "../../azu"
require "../verified"
require "./finding"
require "./workflows"
require "./access"

module Azu
  # Checks on the parts of an app that are plain data: the durable runs it declares (`Azu::Runs.define`) and the
  # access rules of its routes. Nothing runs: a run's steps, waits and compensations are read from its definition,
  # a route's rules from its `RouteOptions`. `azu verify` prints `Verify.to_json` in its `models` step and fails on
  # a finding of severity `error`.
  #
  # ```
  # require "azu/verify"
  #
  # Azu::Verify.findings.each { |finding| puts finding.line }
  # ```
  #
  # Requiring it does no work. The checks are listed in `CHECKS`; `rule` adds your own, `exempt` (or the
  # `Azu::Verify::Exempt` annotation on an endpoint) mutes one check for one subject, with a reason.
  module Verify
    # What `azu verify` looks for in the program's output, before the JSON document.
    MARKER = "AZU_VERIFY_JSON:"

    # Every built-in check, with the severity of what it finds.
    CHECKS = {
      "runs.ends"            => Severity::Error,
      "runs.waits"           => Severity::Error,
      "runs.compensation"    => Severity::Warning,
      "access.admin_mfa"     => Severity::Error,
      "access.agent_writes"  => Severity::Warning,
      "access.public_writes" => Severity::Warning,
    }

    # A check of your own: given a route, a sentence saying what is wrong with it, or nil.
    alias RouteRule = Proc(Route, String?)

    # One route as the checks read it: its method, its full pattern, the endpoint's type name, its options and the
    # requirement that applies to it (nil when it is public, or when nothing requires a principal).
    record Route, method : Azu::Method, pattern : String, handler : String, options : RouteOptions,
      requirement : ::Azu::Access::Requirement? do
      def subject : String
        "#{method.to_s.upcase} #{pattern}"
      end

      def write? : Bool
        method.post? || method.put? || method.patch? || method.delete?
      end
    end

    class Configuration
      # The roles that may not be reached without MFA (`access.admin_mfa`).
      property privileged_roles : Array(String) = ["admin"]

      # The checks to run; all of `CHECKS` by default.
      property checks : Array(String) = CHECKS.keys

      getter exemptions = [] of Exemption
      getter rules = {} of String => RouteRule

      # Mutes `check` for `subject` (a run name, `run/step`, a route `METHOD /pattern` or an endpoint type name;
      # `*` matches any characters).
      def exempt(check : String, subject : String, because : String) : Nil
        raise ArgumentError.new("Verify.exempt needs a reason") if because.blank?
        @exemptions << Exemption.new(check, subject, because)
      end

      # Adds a check of your own, run on every route. Its findings are errors.
      def rule(name : String, &block : Route -> String?) : Nil
        @rules[name] = block
      end
    end

    class_getter config = Configuration.new

    def self.configure(&) : Nil
      yield config
    end

    # `Configuration#rule` on the global configuration.
    def self.rule(name : String, &block : Route -> String?) : Nil
      config.rule(name, &block)
    end

    # `Configuration#exempt` on the global configuration.
    def self.exempt(check : String, subject : String, because : String) : Nil
      config.exempt(check, subject, because)
    end

    # What every check found in `app`, sorted by check and subject. Exempt findings are listed with their reason.
    def self.findings(app : App = App.default, config : Configuration = self.config) : Array(Finding)
      found = [] of Finding
      found.concat(Workflows.findings) if wants_runs?(config)
      found.concat(Access.findings(app, config))
      found.select! { |finding| config.checks.includes?(finding.check) || config.rules.has_key?(finding.check) }
      found.map! { |finding| exempt(finding, config) }
      found.sort_by! { |finding| {finding.check, finding.subject} }
    end

    # True when nothing found is an error that is not exempt.
    def self.ok?(findings : Array(Finding) = self.findings) : Bool
      findings.none?(&.failing?)
    end

    # The document `azu verify` reads: `{"v": 1, "ok": ..., "findings": [...]}`.
    def self.to_json(app : App = App.default, config : Configuration = self.config) : String
      found = findings(app, config)
      {v: 1, ok: ok?(found), findings: found}.to_json
    end

    # Prints `MARKER` and the document on one line: what the scratch program of `azu verify` does.
    def self.print(io : IO = STDOUT, app : App = App.default) : Nil
      io << MARKER << to_json(app) << '\n'
      io.flush
    end

    private def self.wants_runs?(config : Configuration) : Bool
      config.checks.any?(&.starts_with?("runs."))
    end

    private def self.exempt(finding : Finding, config : Configuration) : Finding
      reason = config.exemptions.find { |entry| entry.check == finding.check && entry.covers?(finding) }.try(&.because)
      reason ||= annotated(finding)
      reason ? finding.exempted(reason) : finding
    end

    # The reason an `Azu::Verify::Exempt` annotation on the finding's endpoint gives for its check.
    private def self.annotated(finding : Finding) : String?
      handler = finding.handler || return
      {% begin %}
        case {handler, finding.check}
        {% for type in Azu::Endpoint.includers %}
          {% for ann in type.annotations(Azu::Verify::Exempt) %}
            {% raise "#{type}: @[Azu::Verify::Exempt] needs the check and `because:`" unless ann[0] && ann[:because] %}
            when { {{ type.name.stringify }}, {{ ann[0] }} } then {{ ann[:because] }}
          {% end %}
        {% end %}
        else
          nil
        end
      {% end %}
    end
  end
end
