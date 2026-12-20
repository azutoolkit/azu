require "http/request"
require "uri"

module Azu
  module Auth
    # Whether a request may come from the page that sent it. An agent, a CLI or a server names no `Origin`; a browser
    # does, and a page on another site must not reach endpoints meant for agents (DNS rebinding: a name that pointed
    # at the attacker's server now points at `localhost`). Used by `Handler::AgentGate` and `MCP::Handler`.
    module Origin
      # True without an `Origin` header, for an origin listed in `allowed`, and for one whose host (and port) is the
      # `Host` the request was sent to.
      def self.allowed?(request : HTTP::Request, allowed : Enumerable(String) = [] of String) : Bool
        return true unless origin = request.headers["Origin"]?
        return true if allowed.includes?(origin)
        host = request.headers["Host"]? || return false
        uri = URI.parse(origin)
        authority = uri.port ? "#{uri.host}:#{uri.port}" : uri.host
        authority == host
      rescue URI::Error
        false
      end
    end
  end
end
