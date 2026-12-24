module Azu
  module Verify
    # The checks on the access rules of an app's routes, mounted apps included. Each route is read with the
    # requirement that applies to it (`Router::Route#effective_requirement`: its own, its scope's, its endpoint's, or
    # the verb default of `c.auth`). The `c.auth` that counts, for its defaults and its role hierarchy, is the one of
    # the app that declares the route: a mounted app serves its routes with its own configuration.
    module Access
      # Every route of `app`, as the checks read it. The `HEAD` route azu adds beside each `GET` is left out: it
      # has the same rules.
      def self.routes(app : App) : Array(Route)
        routes_with_auth(app).map(&.first)
      end

      def self.findings(app : App, config : Configuration) : Array(Finding)
        found = [] of Finding
        routes_with_auth(app).each do |route, auth|
          admin_mfa(route, auth, config).try { |finding| found << finding }
          agent_writes(route).try { |finding| found << finding }
          public_writes(route).try { |finding| found << finding }
          config.rules.each do |name, rule|
            rule.call(route).try { |message| found << Finding.of(name, route.subject, message, route.handler) }
          end
        end
        found
      end

      # `access.admin_mfa`: a route that only a privileged role reaches must also ask for MFA. `auth` is the
      # configuration of the app that declares the route.
      def self.admin_mfa(route : Route, auth : Auth::Configuration, config : Configuration) : Finding?
        requirement = route.requirement || return
        return if requirement.mfa_requirement?
        role = requirement.roles.find { |name| privileged?(name, auth, config) } || return
        Finding.of("access.admin_mfa", route.subject,
          "needs the role #{role} but not MFA: add `require_mfa!` to the endpoint (or `mfa: true` on the route)", route.handler)
      end

      # `access.agent_writes`: a route that changes something and invites AI agents (`agents_allowed!`, or
      # `mcp_tool`) without `require_delegation` lets an agent act on its own, for no person.
      def self.agent_writes(route : Route) : Finding?
        return unless route.write?
        requirement = route.requirement
        return if requirement.try(&.agents) == :forbidden
        return if requirement.try(&.delegation)
        invited = requirement.try(&.agents) == :allowed || tool?(route.handler)
        return unless invited
        Finding.of("access.agent_writes", route.subject,
          "changes something, is open to agents and does not `require_delegation`: an agent can do it for no person",
          route.handler)
      end

      # `access.public_writes`: a public route that changes something and skips the CSRF check can be called by any
      # page on the web.
      def self.public_writes(route : Route) : Finding?
        return unless route.write? && route.options.public? && route.options.csrf_exempt?
        Finding.of("access.public_writes", route.subject,
          "is public, changes something and skips the CSRF check: make sure it checks a signature or a token itself",
          route.handler)
      end

      # What `routes` lists, each route with the auth configuration of the app that declares it.
      private def self.routes_with_auth(app : App) : Array(Tuple(Route, Auth::Configuration))
        app.router.leaf_routes.compact_map do |(pattern, route, router)|
          next if route.auto_head?
          auth = (router.mounted_as.try(&.child) || app.config).auth
          requirement = route.effective_requirement(auth)
          {Route.new(route.method, pattern, route.target.handler_name, route.options, requirement), auth}
        end
      end

      # True when only `role` or a role above it (in `c.auth.roles`, lowest first) reaches a route that needs `role`,
      # and one of those is privileged.
      private def self.privileged?(role : String, auth : Auth::Configuration, config : Configuration) : Bool
        return true if config.privileged_roles.includes?(role)
        index = auth.role_index(role) || return false
        lowest = config.privileged_roles.compact_map { |name| auth.role_index(name) }.min?
        lowest ? index >= lowest : false
      end

      private def self.tool?(handler : String) : Bool
        {% if Azu.has_constant?("MCP") %}
          !Azu::MCP.declared(handler).nil?
        {% else %}
          false
        {% end %}
      end
    end
  end
end
