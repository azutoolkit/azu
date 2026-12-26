require "http/server"
require "socket"
require "uri"

module Azu
  module Dev
    # Which requests may reach the dashboard endpoints that run code (the CQL and task runners): the dashboard's own
    # page, opened by a browser on this machine. The dashboard itself already answers in development only.
    #
    # On top of the SQL playground's rules (loopback client, custom header, same origin) the `Host` must be a loopback
    # name: a hostile page whose DNS name is re-pointed at 127.0.0.1 is same-origin with this app, and passes the
    # others. A request a tunnel or proxy forwards for a client elsewhere is refused too.
    module LocalRequest
      # Why the request is refused, or nil when it may go on.
      def self.refusal(request : HTTP::Request) : String?
        return "Only a browser on the machine that runs the app can use this" unless loopback_client?(request)
        return "Open the dashboard at localhost or 127.0.0.1 to use this" unless loopback_host?(request)
        "Cross-origin request refused" unless same_origin?(request)
      end

      # Sent by the dashboard's script: the custom header, and no `Origin` but the page's own.
      def self.same_origin?(request : HTTP::Request) : Bool
        return false unless request.headers["X-Requested-With"]? == "azu-dashboard"
        return true unless origin = request.headers["Origin"]?
        uri = URI.parse(origin)
        origin_host = uri.port ? "#{uri.host}:#{uri.port}" : uri.host
        origin_host.try(&.downcase) == request.headers["Host"]?.try(&.downcase)
      end

      private def self.loopback_client?(request : HTTP::Request) : Bool
        address = request.remote_address
        return false unless address.is_a?(Socket::IPAddress) && address.loopback?
        forwarded = request.headers["X-Forwarded-For"]?.try(&.split(',')) || [] of String
        request.headers["Forwarded"]?.try(&.scan(/for=([^;,]+)/i) { |found| forwarded << found[1] })
        forwarded.all? { |client| loopback_name?(client.strip.strip('"')) }
      end

      private def self.loopback_host?(request : HTTP::Request) : Bool
        host = request.headers["Host"]?
        !host.nil? && loopback_name?(host)
      end

      # A loopback name or address, with or without a port.
      private def self.loopback_name?(value : String) : Bool
        name = value.downcase
        name = name.sub(/:\d+\z/, "") if name.starts_with?('[') || name.count(':') == 1
        name = name.lchop('[').rchop(']')
        name == "localhost" || name.ends_with?(".localhost") || name == "::1" || name.matches?(/\A127(?:\.\d{1,3}){3}\z/)
      end
    end
  end
end
