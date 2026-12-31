require "http/server"
require "socket"
require "uri"
require "../auth/origin"

module Azu
  module Dev
    # Which requests may reach the dashboard. It answers in development only, and has no login.
    #
    # A page whose DNS name is re-pointed at 127.0.0.1 (DNS rebinding) is same-origin with this app, so the `Host` decides
    # in every rule:
    #
    # - `host_refusal`, for the pages that show data: an IP address or a localhost name. The browser may be on another
    #   machine, as it is when the app runs in a container.
    # - `reader_refusal`, for the pages with the mail other people sent: a browser on this machine at a loopback name.
    # - `refusal`, for the endpoints that run code (the SQL editor, the rows of a table, the CQL and task runners, inbound mail): the dashboard's own
    #   page, opened by a browser on this machine at a loopback name. A request a tunnel or proxy forwards for a client
    #   elsewhere is refused too.
    module LocalRequest
      # Why the request may not read a page, or nil when it may. A request without a `Host` is not a browser's.
      def self.host_refusal(request : HTTP::Request) : String?
        "Open the dashboard at localhost or an IP address: any site could own another name" if Auth::Origin.foreign_host?(request)
      end

      # Why the request may not run code, or nil when it may go on.
      def self.refusal(request : HTTP::Request) : String?
        reader_refusal(request) || ("Cross-origin request refused" unless same_origin?(request))
      end

      # Why the request may not open a page with what other people wrote, or nil when it may: `refusal` for a link, which
      # sends no header of the script's.
      def self.reader_refusal(request : HTTP::Request) : String?
        return "Only a browser on the machine that runs the app can use this" unless loopback_client?(request)
        "Open the dashboard at localhost or 127.0.0.1 to use this" unless loopback_host?(request)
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
