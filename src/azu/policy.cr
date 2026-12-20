require "./auth/principal"
require "./auth/access"

module Azu
  # What one principal may do with one record: a struct whose methods answer yes or no.
  #
  # ```
  # struct PostPolicy
  #   include Azu::Policy(Post)
  #
  #   def update? : Bool
  #     record.author_id == principal.id || role?(:admin)
  #   end
  # end
  # ```
  #
  # An endpoint asks with `authorize post, PostPolicy, :update?` (403 unless the answer is yes) or
  # `allowed?(post, PostPolicy, :update?)` (the answer itself). The question is a method call the compiler
  # checks: one the policy does not define does not compile.
  #
  # Roles and permissions on the route (`require_role`, `requires:`) say who may call the endpoint at all;
  # a policy says what that caller may do with this record.
  #
  # The module can also go into a generic base of your own (`abstract struct ApplicationPolicy(R)`), for
  # questions every policy shares.
  module Policy(R)
    # Who asks.
    getter principal : ::Azu::Auth::Principal
    # What they ask about.
    getter record : R

    def initialize(@principal : ::Azu::Auth::Principal, @record : R)
    end

    # Whether the principal has *role*, or one above it in `config.auth.roles` (`role_hierarchy`).
    private def role?(role : Symbol | String) : Bool
      ::Azu::Access.role(role).satisfied_by?(principal, ::Azu.current_config.auth.roles)
    end

    # Whether the principal holds *permission*.
    private def permission?(permission : Symbol | String) : Bool
      principal.has_permission?(permission)
    end

    # Whether an AI agent asks (`Auth::Agent`), on its own or for a person: `!agent?` keeps a decision for people.
    private def agent? : Bool
      principal.agent?
    end

    # Whether a person asks (anyone who is not an agent).
    private def human? : Bool
      principal.human?
    end
  end
end
