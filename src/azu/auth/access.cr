require "http/server"
require "../method"
require "./principal"

module Azu
  # Declarative route access requirements (ordered roles and permission sets).
  #
  # ```
  # app.router.get "/queues", ListEndpoint.new(queues),
  #   requires: Azu::Access.role(:viewer),
  #   summary: "List the queues"
  #
  # app.router.post "/queues/:name/purge", PurgeEndpoint.new(queues),
  #   requires: Azu::Access.role(:operator) & Azu::Access.permissions("queues:purge")
  # ```
  module Access
    class Requirement
      getter all_permissions : Array(String)
      getter? mfa : Bool
      getter acr : String?
      getter? social : Bool

      # The lists of which one entry is enough. Each rule that was combined keeps its own list, and a caller must
      # match an entry of every one of them.
      getter role_groups : Array(Array(String))
      getter any_permission_groups : Array(Array(String))
      getter amr_groups : Array(Array(String))
      getter auth_provider_groups : Array(Array(String))

      # What the route says about AI agents (`Auth::Principal#agent?`): `:forbidden` (people only), `:allowed` (agents
      # may call it, which matters with `c.auth.agents = :opt_in`), or nil (nothing said).
      getter agents : Symbol?
      # Non-nil when an agent must act for a person (`Auth::Agent#delegated?`) holding these scopes.
      getter delegation : Array(String)?

      def_equals_and_hash @role_groups, @all_permissions, @any_permission_groups, @mfa, @amr_groups, @acr, @social,
        @auth_provider_groups, @agents, @delegation

      def initialize(
        role : String? = nil,
        @all_permissions : Array(String) = [] of String,
        any_permissions : Array(String) = [] of String,
        *,
        roles : Array(String)? = nil,
        @mfa : Bool = false,
        amr : Array(String) = [] of String,
        @acr : String? = nil,
        @social : Bool = false,
        auth_providers : Array(String) = [] of String,
        @agents : Symbol? = nil,
        @delegation : Array(String)? = nil,
      )
        @role_groups = group(roles || (role ? [role] : [] of String))
        @any_permission_groups = group(any_permissions)
        @amr_groups = group(amr)
        @auth_provider_groups = group(auth_providers)
        unless @agents.nil? || AGENT_RULES.includes?(@agents)
          raise ArgumentError.new("agents: must be :forbidden or :allowed (got #{@agents.inspect})")
        end
      end

      AGENT_RULES = {:forbidden, :allowed}

      # Every role that a rule names. With several `role_groups`, a caller needs one of each.
      def roles : Array(String)
        @role_groups.flatten.uniq!
      end

      # Every permission of the `any_permission_groups`.
      def any_permissions : Array(String)
        @any_permission_groups.flatten.uniq!
      end

      # Every method of the `amr_groups`.
      def amr : Array(String)
        @amr_groups.flatten.uniq!
      end

      # Every provider of the `auth_provider_groups`.
      def auth_providers : Array(String)
        @auth_provider_groups.flatten.uniq!
      end

      # Primary required role (or `nil` when none was set).
      def role : String?
        @role_groups.first?.try(&.first?)
      end

      # The role each rule asks for first, without those that a higher one in `role_hierarchy` brings along.
      def needed_roles(role_hierarchy : Array(String) = [] of String) : Array(String)
        needed = @role_groups.map(&.first).uniq!
        highest = needed.compact_map { |name| role_hierarchy.index(name) }.max?
        needed.reject { |name| role_hierarchy.index(name).try { |index| index < (highest || index) } }
      end

      # True when this requirement mandates MFA, a specific `amr`, or a specific `acr`.
      def mfa_requirement? : Bool
        @mfa || !@amr_groups.empty? || !@acr.nil?
      end

      # Both requirements: a caller must meet this one and *other*, so a combination is never looser than either. Of
      # two lists of which one entry is enough (roles, `any_permissions`, `amr`, `auth_providers`) it takes an entry of
      # each. Two different `acr` values raise, since a caller has one.
      def &(other : Requirement) : Requirement
        both = Requirement.new(
          all_permissions: @all_permissions | other.all_permissions,
          mfa: @mfa || other.mfa?,
          acr: combine_acr(@acr, other.acr),
          social: @social || other.social?,
          agents: combine_agents(@agents, other.agents),
          delegation: combine_delegation(@delegation, other.delegation)
        )
        {self, other}.each { |rule| both.add_groups(rule) }
        both
      end

      # :nodoc:
      protected def add_groups(rule : Requirement) : Nil
        @role_groups |= rule.role_groups
        @any_permission_groups |= rule.any_permission_groups
        @amr_groups |= rule.amr_groups
        @auth_provider_groups |= rule.auth_provider_groups
      end

      # A rule without entries asks for nothing.
      private def group(entries : Array(String)) : Array(Array(String))
        entries.empty? ? [] of Array(String) : [entries]
      end

      private def combine_acr(left : String?, right : String?) : String?
        return left || right unless left && right
        return left if left.compare(right, case_insensitive: true).zero?

        raise ArgumentError.new("Two access rules ask for different acr values (#{left.inspect} and #{right.inspect}), " \
                                "and a caller has one: name it in one place, in the scope or on the route")
      end

      # Why `principal`, an agent, may not use a route with this requirement: `"humans_only"`,
      # `"delegation_required"` or (with `opt_in`, i.e. `c.auth.agents = :opt_in`) `"agents_not_allowed"`. Nil for a
      # person, or for an agent the rules let through.
      def agent_refusal(principal : Auth::Principal, opt_in : Bool = false) : String?
        return unless principal.agent?
        return "humans_only" if @agents == :forbidden
        if scopes = @delegation
          delegated = principal.as?(Auth::Agent).try(&.delegated?) || false
          return "delegation_required" unless delegated && scopes.all? { |scope| principal.has_scope?(scope) }
          return
        end
        "agents_not_allowed" if opt_in && @agents != :allowed
      end

      private def combine_agents(left : Symbol?, right : Symbol?) : Symbol?
        return :forbidden if left == :forbidden || right == :forbidden
        left || right
      end

      private def combine_delegation(left : Array(String)?, right : Array(String)?) : Array(String)?
        return right unless left
        return left unless right
        (left + right).uniq
      end

      # True when `principal` satisfies the role, permission, social, and MFA rules of this requirement.
      # When `role_hierarchy` is non-empty (ordered from lowest to highest privilege), a principal
      # holding a role at or above a required role's index satisfies the role check.
      def satisfied_by?(principal : Auth::Principal, role_hierarchy : Array(String) = [] of String) : Bool
        role_and_permissions_satisfied_by?(principal, role_hierarchy) && mfa_satisfied_by?(principal)
      end

      # True when `principal` satisfies the role, permission, and social provider rules of this requirement.
      def role_and_permissions_satisfied_by?(principal : Auth::Principal, role_hierarchy : Array(String) = [] of String) : Bool
        return false unless @role_groups.all?(&.any? { |required| role_satisfied?(principal, required, role_hierarchy) })
        return false unless @all_permissions.all? { |perm| principal.has_permission?(perm) }
        return false unless @any_permission_groups.all?(&.any? { |perm| principal.has_permission?(perm) })
        return false unless social_satisfied?(principal)
        return false if agent_refusal(principal)

        true
      end

      # True when `principal` satisfies the MFA, `amr`, and `acr` constraints of this requirement.
      def mfa_satisfied_by?(principal : Auth::Principal) : Bool
        return false if @mfa && !principal.mfa_verified?

        return false unless @amr_groups.all?(&.any? { |method| principal.has_amr?(method) })

        if expected_acr = @acr
          return false unless principal.acr.try(&.downcase) == expected_acr.downcase
        end

        true
      end

      # Human-readable summary used in OpenAPI descriptions and error diagnostics.
      def summary : String
        parts = [] of String
        append_role_summary(parts)
        parts << "permissions #{@all_permissions.map { |perm| "`#{perm}`" }.join(", ")}" unless @all_permissions.empty?
        @any_permission_groups.each { |perms| parts << "any permission of #{quoted(perms)}" }
        append_mfa_and_social_summary(parts)
        append_agent_summary(parts)
        parts.empty? ? "authenticated" : parts.join(" and ")
      end

      private def append_role_summary(parts : Array(String)) : Nil
        @role_groups.each { |names| parts << "role #{"in " if names.size > 1}#{quoted(names)}" }
      end

      private def quoted(names : Array(String)) : String
        names.join(", ") { |name| "`#{name}`" }
      end

      private def append_agent_summary(parts : Array(String)) : Nil
        if @agents == :forbidden
          parts << "people only"
        elsif scopes = @delegation
          parts << (scopes.empty? ? "agents acting for a person" : "agents acting for a person with #{scopes.map { |scope| "`#{scope}`" }.join(", ")}")
        end
      end

      private def append_mfa_and_social_summary(parts : Array(String)) : Nil
        parts << "MFA" if @mfa
        @amr_groups.each { |methods| parts << "AMR in #{quoted(methods)}" }
        if expected_acr = @acr
          parts << "ACR `#{expected_acr}`"
        end
        @auth_provider_groups.each { |providers| parts << "social provider in #{quoted(providers)}" }
        parts << "social login" if @social && @auth_provider_groups.empty?
      end

      private def social_satisfied?(principal : Auth::Principal) : Bool
        return false if @social && !principal.social_authenticated?
        return true if @auth_provider_groups.empty?

        provider = principal.auth_provider.try(&.downcase) || return false
        @auth_provider_groups.all?(&.any? { |allowed| allowed.downcase == provider })
      end

      private def role_satisfied?(principal : Auth::Principal, required : String, hierarchy : Array(String)) : Bool
        if !hierarchy.empty? && (req_idx = hierarchy.index(required))
          principal.roles.any? do |held|
            if held == required
              true
            elsif held_idx = hierarchy.index(held)
              held_idx >= req_idx
            else
              false
            end
          end
        else
          principal.has_role?(required)
        end
      end
    end

    # Requires at least `role` (or any of the given `roles`, or a higher role in `config.auth.roles`).
    def self.role(*roles : Symbol | String) : Requirement
      Requirement.new(roles: roles.map(&.to_s).to_a)
    end

    # Requires any of the given `roles` (or a higher role in `config.auth.roles`).
    def self.role(roles : Enumerable) : Requirement
      Requirement.new(roles: roles.map(&.to_s).to_a)
    end

    # Requires all listed permissions.
    def self.permissions(*permissions : Symbol | String) : Requirement
      Requirement.new(all_permissions: permissions.map(&.to_s).to_a)
    end

    # Requires all listed permissions.
    def self.permissions(permissions : Enumerable) : Requirement
      Requirement.new(all_permissions: permissions.map(&.to_s).to_a)
    end

    # Requires at least one of the listed permissions.
    def self.any_permission(*permissions : Symbol | String) : Requirement
      Requirement.new(any_permissions: permissions.map(&.to_s).to_a)
    end

    # Requires at least one of the listed permissions.
    def self.any_permission(permissions : Enumerable) : Requirement
      Requirement.new(any_permissions: permissions.map(&.to_s).to_a)
    end

    # OAuth 2.0 alias for `permissions`: requires all listed scopes.
    def self.scopes(*scopes : Symbol | String) : Requirement
      permissions(*scopes)
    end

    # OAuth 2.0 alias for `permissions`: requires all listed scopes.
    def self.scopes(scopes : Enumerable) : Requirement
      permissions(scopes)
    end

    # OAuth 2.0 alias for `any_permission`: requires at least one of the listed scopes.
    def self.any_scope(*scopes : Symbol | String) : Requirement
      any_permission(*scopes)
    end

    # OAuth 2.0 alias for `any_permission`: requires at least one of the listed scopes.
    def self.any_scope(scopes : Enumerable) : Requirement
      any_permission(scopes)
    end

    # Requires multi-factor authentication (`principal.mfa_verified?`), optionally constraining `acr`.
    def self.mfa(*, acr : (Symbol | String)? = nil) : Requirement
      Requirement.new(mfa: true, acr: acr.try(&.to_s))
    end

    # Requires multi-factor authentication (`principal.mfa_verified?`), optionally constraining
    # allowed Authentication Methods References (`amr`) and/or `acr`.
    def self.mfa(*amr : Symbol | String, acr : (Symbol | String)? = nil) : Requirement
      Requirement.new(mfa: true, amr: amr.map(&.to_s).to_a, acr: acr.try(&.to_s))
    end

    # Requires multi-factor authentication (`principal.mfa_verified?`) with an `Enumerable` of `amr` values.
    def self.mfa(amr : Enumerable, *, acr : (Symbol | String)? = nil) : Requirement
      Requirement.new(mfa: true, amr: amr.map(&.to_s).to_a, acr: acr.try(&.to_s))
    end

    # Requires authentication via Authly cryptographic challenge-response (`challenge_response` / `urn:ietf:params:oauth:grant-type:challenge`).
    def self.challenge_response : Requirement
      Requirement.new(
        mfa: true,
        amr: ["challenge_response", "urn:ietf:params:oauth:grant-type:challenge"]
      )
    end

    # Requires social sign-in authentication via any configured social OAuth/OIDC provider.
    def self.social : Requirement
      Requirement.new(social: true)
    end

    # Requires social sign-in authentication, constrained to one of the listed `providers` (e.g. `:google`, `:github`).
    def self.social(*providers : Symbol | String) : Requirement
      Requirement.new(social: true, auth_providers: providers.map(&.to_s).to_a)
    end

    # Requires social sign-in authentication constrained to an `Enumerable` of `providers`.
    def self.social(providers : Enumerable) : Requirement
      Requirement.new(social: true, auth_providers: providers.map(&.to_s).to_a)
    end

    # Requires an authenticated principal without a specific role or permission constraint.
    def self.authenticated : Requirement
      Requirement.new
    end

    # Refuses AI agents (`Auth::Principal#agent?`), whether or not they act for a person: `403 humans_only`.
    def self.humans_only : Requirement
      Requirement.new(agents: :forbidden)
    end

    # Lets agents call the route when `c.auth.agents = :opt_in` (with the default, `:allowed`, they already may).
    def self.agents_allowed : Requirement
      Requirement.new(agents: :allowed)
    end

    # An agent must act for a person (an RFC 8693 `act` token, `Auth::Agent#delegated?`) and hold all `scopes`:
    # `403 delegation_required` otherwise. A person passes. Counts as opting in under `c.auth.agents = :opt_in`.
    def self.delegated(*scopes : Symbol | String) : Requirement
      Requirement.new(delegation: scopes.map(&.to_s).to_a)
    end

    # `delegated` with an `Enumerable` of scopes.
    def self.delegated(scopes : Enumerable) : Requirement
      Requirement.new(delegation: scopes.map(&.to_s).to_a)
    end
  end

  # Composable metadata and security options for a route, scope, or `Azu::Endpoint`.
  #
  # Options compose in three layers:
  # `scope_defaults.merge(endpoint.route_options).merge(call_site_options)`.
  class RouteOptions
    getter requires : Access::Requirement?
    getter public : Bool?
    getter enrolment_exempt : Bool?
    getter csrf_exempt : Bool?
    getter audit : Bool?
    getter audit_action : String?
    getter audit_critical : Bool?
    getter summary : String?
    getter description : String?
    getter max_body_size : UInt64?
    getter content_types : Array(String)?
    getter success_status : Int32?

    def initialize(
      requires : Access::Requirement? = nil,
      @public : Bool? = nil,
      @enrolment_exempt : Bool? = nil,
      @csrf_exempt : Bool? = nil,
      @audit : Bool? = nil,
      @audit_action : String? = nil,
      @audit_critical : Bool? = nil,
      @summary : String? = nil,
      @description : String? = nil,
      @max_body_size : UInt64? = nil,
      @content_types : Array(String)? = nil,
      @success_status : Int32? = nil,
      *,
      role : (Symbol | String)? = nil,
      roles : Enumerable? = nil,
      permissions : Enumerable? = nil,
      any_permission : Enumerable? = nil,
      scopes : Enumerable? = nil,
      any_scope : Enumerable? = nil,
      mfa : Bool? = nil,
      amr : Enumerable? = nil,
      acr : (Symbol | String)? = nil,
      challenge_response : Bool? = nil,
      social : (Bool | Symbol | String | Enumerable)? = nil,
      humans_only : Bool? = nil,
      agents_allowed : Bool? = nil,
      delegation : Enumerable? = nil,
    )
      req = combine_requirement(requires, role) { |val| Access.role(val) }
      req = combine_requirement(req, roles) { |val| Access.role(val) }
      req = combine_requirement(req, permissions) { |val| Access.permissions(val) }
      req = combine_requirement(req, any_permission) { |val| Access.any_permission(val) }
      req = combine_requirement(req, scopes) { |val| Access.scopes(val) }
      req = combine_requirement(req, any_scope) { |val| Access.any_scope(val) }
      req = combine_mfa_and_social_requirements(req, mfa, amr, acr, challenge_response, social)
      req = merge_optional_requirement(req, humans_only ? Access.humans_only : nil)
      req = merge_optional_requirement(req, agents_allowed ? Access.agents_allowed : nil)
      req = combine_requirement(req, delegation) { |val| Access.delegated(val) }
      @requires = (@public == true) ? nil : req
    end

    private def combine_mfa_and_social_requirements(
      req : Access::Requirement?,
      mfa : Bool?,
      amr : Enumerable?,
      acr : (Symbol | String)?,
      challenge_response : Bool?,
      social : (Bool | Symbol | String | Enumerable)?,
    ) : Access::Requirement?
      req = merge_optional_requirement(req, build_mfa_requirement(mfa, amr, acr))
      req = merge_optional_requirement(req, challenge_response ? Access.challenge_response : nil)
      merge_optional_requirement(req, build_social_requirement(social))
    end

    private def build_mfa_requirement(
      mfa : Bool?,
      amr : Enumerable?,
      acr : (Symbol | String)?,
    ) : Access::Requirement?
      return unless mfa == true || amr || acr
      amr_list = amr ? amr.map(&.to_s).to_a : [] of String
      Access::Requirement.new(
        mfa: true,
        amr: amr_list,
        acr: acr.try(&.to_s)
      )
    end

    private def merge_optional_requirement(
      existing : Access::Requirement?,
      added : Access::Requirement?,
    ) : Access::Requirement?
      return existing unless added
      existing ? (existing & added) : added
    end

    private def build_social_requirement(social : (Bool | Symbol | String | Enumerable)?) : Access::Requirement?
      case social
      when Bool
        social ? Access.social : nil
      when Symbol, String
        Access.social(social)
      when Enumerable
        Access.social(social)
      end
    end

    private def combine_requirement(existing : Access::Requirement?, value, &) : Access::Requirement?
      return existing unless value
      added = yield value
      existing ? (existing & added) : added
    end

    def public? : Bool
      @public || false
    end

    def enrolment_exempt? : Bool
      @enrolment_exempt || false
    end

    def csrf_exempt? : Bool
      @csrf_exempt || false
    end

    def audit_critical? : Bool
      @audit_critical || false
    end

    # Combines `req` with any existing `requires` on this `RouteOptions` using `Requirement#&`
    # and marks `public` as `false`. Used by declarative macros inside `Azu::Endpoint`.
    def with_requirement(req : Access::Requirement) : RouteOptions
      combined = @requires.try { |existing| existing & req } || req
      copy_with(requires: combined, public: false)
    end

    # Returns a new `RouteOptions` where fields explicitly set on `other` override `self`.
    # The access rules of both hold (`Requirement#&`).
    # If `other` sets `public: true`, any inherited `requires` is cleared, and a rule merged later starts over.
    # If `other` sets `requires` without setting `public: true`, `public` becomes `false`.
    def merge(other : RouteOptions) : RouteOptions
      merged_public, merged_requires = merge_access(other)

      RouteOptions.new(
        requires: merged_requires,
        public: merged_public,
        enrolment_exempt: pick_bool(other.enrolment_exempt, @enrolment_exempt),
        csrf_exempt: pick_bool(other.csrf_exempt, @csrf_exempt),
        audit: pick_bool(other.audit, @audit),
        audit_action: other.audit_action || @audit_action,
        audit_critical: pick_bool(other.audit_critical, @audit_critical),
        summary: other.summary || @summary,
        description: other.description || @description,
        max_body_size: other.max_body_size || @max_body_size,
        content_types: other.content_types || @content_types,
        success_status: other.success_status || @success_status,
      )
    end

    private def merge_access(other : RouteOptions) : Tuple(Bool?, Access::Requirement?)
      return {true, nil} if other.public == true

      combined_req = if (r1 = @requires) && (r2 = other.requires)
                       r1 & r2
                     else
                       other.requires || @requires
                     end
      if other.public == false || !other.requires.nil?
        {false, combined_req}
      else
        {@public, (@public == true) ? nil : @requires}
      end
    end

    private def pick_bool(override : Bool?, fallback : Bool?) : Bool?
      override.nil? ? fallback : override
    end

    # Returns a copy of `self` with selected fields updated.
    def copy_with(
      requires : Access::Requirement? = @requires,
      public : Bool? = @public,
      enrolment_exempt : Bool? = @enrolment_exempt,
      csrf_exempt : Bool? = @csrf_exempt,
      audit : Bool? = @audit,
      audit_action : String? = @audit_action,
      audit_critical : Bool? = @audit_critical,
      summary : String? = @summary,
      description : String? = @description,
      max_body_size : UInt64? = @max_body_size,
      content_types : Array(String)? = @content_types,
      success_status : Int32? = @success_status,
    ) : RouteOptions
      RouteOptions.new(
        requires: requires,
        public: public,
        enrolment_exempt: enrolment_exempt,
        csrf_exempt: csrf_exempt,
        audit: audit,
        audit_action: audit_action,
        audit_critical: audit_critical,
        summary: summary,
        description: description,
        max_body_size: max_body_size,
        content_types: content_types,
        success_status: success_status,
      )
    end
  end

  # Configuration for audit logging (`c.audit`).
  class AuditConfiguration
    # Whether the `Auth::AuditHook` is enabled.
    property? enabled : Bool = false

    # Optional rate limit on anonymous (unauthenticated) audit events per client address per `anonymous_rate_window`.
    # When exceeded, suppresses further anonymous events in the window and emits one `"audit.rate_limited"` event.
    property anonymous_rate_limit : Int32? = nil

    # Time window for `anonymous_rate_limit`.
    property anonymous_rate_window : Time::Span = 1.minute

    # Error code returned with `503 Service Unavailable` when an `audit_critical: true` pre-action write fails.
    property critical_error_code : String = "audit_unavailable"

    # Error message returned with `503 Service Unavailable` when an `audit_critical: true` pre-action write fails.
    property critical_error_message : String = "Audit log unavailable"
  end

  module Auth
    abstract class Authenticator
    end

    # Configuration for authentication, role hierarchy, per-verb access defaults, and enrolment gates.
    class Configuration
      @enabled : Bool = false
      @enabled_explicit : Bool = false

      # Enables the preset auth pipeline in `App#default_handlers`.
      # Automatically becomes `true` when an authenticator is configured unless explicitly set to `false`.
      def enabled? : Bool
        @enabled
      end

      def enabled=(value : Bool) : Bool
        @enabled_explicit = true
        @enabled = value
      end

      # The authenticator used by `Handler::Authentication` when none is passed explicitly.
      property authenticator : Authenticator? = nil

      # Enables `c.auth` unless `c.auth.enabled = false` was explicitly set by the caller.
      protected def enable_by_convention! : Nil
        @enabled = true unless @enabled_explicit
      end

      # When `true`, mounts Authly's OAuth 2.0 / OIDC provider endpoints on `router` at boot.
      property? oauth_provider : Bool = false

      # Ordered role names from lowest to highest privilege (e.g. `["viewer", "operator", "admin"]`).
      getter roles : Array(String) = [] of String

      # Single underlying per-verb default requirement table.
      getter verb_defaults : Hash(Azu::Method, Access::Requirement) = {} of Azu::Method => Access::Requirement

      # Fallback default requirement when no per-verb entry in `verb_defaults` matches.
      property default_access : Access::Requirement? = nil

      # Optional custom enrolment gate proc returning `true` when access is allowed or `false` when enrolment is pending.
      # When `nil`, `principal.enrolment_pending?` is checked.
      property enrolment_gate : Proc(Principal, Router::Route, Bool)? = nil

      # Error code emitted on `403` when an account fails the enrolment gate (e.g. `"mfa_enrolment_required"`).
      property enrolment_error_code : String = "enrolment_required"

      # Error message emitted on `403` when an account fails the enrolment gate.
      property enrolment_error_message : String = "Account enrolment must be completed before accessing this resource"

      # Optional custom MFA gate proc returning `true` when MFA is satisfied or `false` when step-up MFA is required.
      # When `nil`, `requirement.mfa_satisfied_by?(principal)` is checked.
      property mfa_gate : Proc(Principal, Router::Route, Bool)? = nil

      # Error code emitted on `403` when a route requires MFA / challenge-response and the principal has not satisfied it.
      property mfa_error_code : String = "mfa_required"

      # Error message emitted on `403` when a route requires MFA / challenge-response and the principal has not satisfied it.
      property mfa_error_message : String = "Multi-factor authentication is required to access this resource"

      # Optional `WWW-Authenticate` challenge header emitted on `403 mfa_required` responses.
      property mfa_www_authenticate : String = "Bearer error=\"insufficient_user_authentication\", error_description=\"Multi-factor authentication required\""

      # What AI agents (`Principal#agent?`) may call: `:allowed` (default: every route that does not say
      # `humans_only!`) or `:opt_in` (only routes that say `agents_allowed!` or `require_delegation`; any other
      # answers `403 agents_not_allowed`).
      getter agents : Symbol = :allowed

      def agents=(mode : Symbol) : Symbol
        unless {:allowed, :opt_in}.includes?(mode)
          raise ArgumentError.new("c.auth.agents must be :allowed or :opt_in (got #{mode.inspect})")
        end
        @agents = mode
      end

      # True when agents may only call routes that opt in (`c.auth.agents = :opt_in`).
      def agents_opt_in? : Bool
        @agents == :opt_in
      end

      # Message emitted with the agent refusals (`humans_only`, `delegation_required`, `agents_not_allowed`).
      property agent_messages : Hash(String, String) = {
        "humans_only"         => "Only a person can do this; an agent cannot",
        "delegation_required" => "An agent may do this only for a person who gave it the scope it needs",
        "agents_not_allowed"  => "This route is not open to agents",
      }

      # Default error code and message for `401` and `403`.
      property unauthorized_code : String = "unauthorized"
      property unauthorized_message : String = "Authentication required"
      property www_authenticate : String = "Bearer"
      property forbidden_code : String = "forbidden"
      property forbidden_message : String = "Insufficient permissions"

      # OpenAPI security scheme name emitted in `components.securitySchemes` and operation `security`.
      property security_scheme_name : String = "bearerAuth"

      # Optional OpenAPI `bearerFormat` (e.g. `"JWT"`) emitted on the HTTP bearer security scheme.
      property bearer_format : String? = nil

      # When `true`, appends a human-readable access requirement summary to OpenAPI operation `description`.
      property? document_requirements_in_description : Bool = false

      # Sets the ordered role hierarchy from lowest to highest privilege.
      def roles=(list : Enumerable) : Array(String)
        @roles = list.map(&.to_s).to_a
      end

      # Conventional role hierarchy setup: sets `roles` from lowest to highest privilege and,
      # unless per-verb or default access was already customized, automatically configures
      # `default_read_role` (`GET`/`HEAD`) to the lowest role and `default_write_role`
      # (`POST`/`PUT`/`PATCH`/`DELETE`) to the second role (or the sole role when only one is given).
      def role_hierarchy(*roles : Symbol | String) : Array(String)
        role_hierarchy(roles)
      end

      # Conventional role hierarchy setup from an `Enumerable`.
      def role_hierarchy(list : Enumerable) : Array(String)
        self.roles = list
        if @verb_defaults.empty? && @default_access.nil? && !@roles.empty?
          self.default_read_role = @roles.first
          self.default_write_role = @roles[1]? || @roles.first
        end
        @roles
      end

      # Returns the index of `role` in `roles` (0 = lowest privilege), or `nil` if unknown.
      def role_index(role : Symbol | String) : Int32?
        @roles.index(role.to_s)
      end

      # Sets the default requirement for a single HTTP verb.
      def default_access(verb : Azu::Method | Symbol | String, requirement : Access::Requirement) : Access::Requirement
        method = verb.is_a?(Azu::Method) ? verb : Azu::Method.parse(verb.to_s)
        @verb_defaults[method] = requirement
      end

      # Sets the default role for a single HTTP verb.
      def default_role(verb : Azu::Method | Symbol | String, role : Symbol | String) : Access::Requirement
        default_access(verb, Access.role(role))
      end

      # Looks up the per-verb default requirement for `method`, falling back to `default_access`.
      def default_access_for(method : Azu::Method) : Access::Requirement?
        found = if method.web_socket?
                  @verb_defaults[Azu::Method::WebSocket]? || @verb_defaults[Azu::Method::Get]?
                else
                  @verb_defaults[method]?
                end
        found || @default_access
      end

      # Convenience setter writing `GET` and `HEAD` entries in `verb_defaults`.
      def default_read_access=(requirement : Access::Requirement) : Access::Requirement
        @verb_defaults[Azu::Method::Get] = requirement
        @verb_defaults[Azu::Method::Head] = requirement
        requirement
      end

      # Convenience setter writing `Access.role(role)` for `GET` and `HEAD` in `verb_defaults`.
      def default_read_role=(role : Symbol | String) : Access::Requirement
        self.default_read_access = Access.role(role)
      end

      # Convenience setter writing `POST`, `PUT`, `PATCH`, and `DELETE` entries in `verb_defaults`.
      def default_write_access=(requirement : Access::Requirement) : Access::Requirement
        @verb_defaults[Azu::Method::Post] = requirement
        @verb_defaults[Azu::Method::Put] = requirement
        @verb_defaults[Azu::Method::Patch] = requirement
        @verb_defaults[Azu::Method::Delete] = requirement
        requirement
      end

      # Convenience setter writing `Access.role(role)` for `POST`, `PUT`, `PATCH`, and `DELETE` in `verb_defaults`.
      def default_write_role=(role : Symbol | String) : Access::Requirement
        self.default_write_access = Access.role(role)
      end
    end
  end
end
