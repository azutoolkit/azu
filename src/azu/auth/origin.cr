require "http/request"
require "uri"

module Azu
  module Auth
    # Whether a request may come from the page that sent it. An agent, a CLI or a server names no `Origin`; a browser
    # does, and a page on another site must not reach endpoints meant for agents. Used by `Handler::AgentGate` and
    # `MCP::Handler`.
    module Origin
      # True without an `Origin` header, for an origin listed in `allowed`, and for one whose host (and port) is the
      # `Host` the request was sent to.
      #
      # With *any_host* false the last rule holds only for a `fixed_host?`. Pass it when nothing else identifies the
      # caller: a site can point its own name at `127.0.0.1` (DNS rebinding), and its page's `Origin` is then the `Host`
      # too. A request that carries credentials is not such a page's: the browser has none for that name. (A principal
      # every request gets, such as a guest, proves nothing.)
      def self.allowed?(request : HTTP::Request, allowed : Enumerable(String) = [] of String, *, any_host : Bool = true) : Bool
        return true unless origin = request.headers["Origin"]?
        return true if allowed.includes?(origin)
        host = request.headers["Host"]? || return false
        uri = URI.parse(origin)
        authority = uri.port ? "#{uri.host}:#{uri.port}" : uri.host
        authority == host && (any_host || fixed_host?(host))
      rescue URI::Error
        false
      end

      # Whether *host* (a `Host` header, with or without a port) is an address or a name of this machine (`localhost`,
      # `*.localhost`): what no DNS record of someone else's can point here.
      def self.fixed_host?(host : String) : Bool
        name = host.downcase.sub(/:\d+\z/, "")
        name == "localhost" || name.ends_with?(".localhost") || !Handler::ClientAddress.parse(host).nil?
      end

      # Whether *request* names a host that is not a `fixed_host?`: a page of another site may be reading the answer, so
      # it must not carry what only a developer may see. A request without a `Host` is not a browser's.
      def self.foreign_host?(request : HTTP::Request) : Bool
        host = request.headers["Host"]?
        !host.nil? && !fixed_host?(host)
      end
    end
  end
end
