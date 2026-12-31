require "openssl"
require "socket"
require "uri"
require "../../../azu"
require "../../auth/dpop"

module Azu
  module Dev
    module Remote
      # The private listener and who decides about it (`config.remote_dashboard`).
      #
      # It is on only when the app requires this file and the process has `REMOTE_DASHBOARD_ENABLED=true`: code alone does
      # not turn it on.
      class Configuration
        # How long an approval is believed before Authority is asked again.
        TRUSTED_FOR = 15.seconds

        # The name of this deployment: the `aud` a token must have, and what a proof is signed for. Nothing needs to answer
        # there. Give production and staging different ones, or a token for one opens the other. `REMOTE_DASHBOARD_URL`.
        property url : String = ENV.fetch("REMOTE_DASHBOARD_URL", "")

        # What the page calls the app, the host of `url` when not set.
        property app_name : String? = ENV["REMOTE_DASHBOARD_APP"]?.presence

        # An address of this machine, never a public one. `REMOTE_DASHBOARD_HOST`, `REMOTE_DASHBOARD_PORT`.
        property host : String = ENV.fetch("REMOTE_DASHBOARD_HOST", "127.0.0.1")
        property port : Int32 = ENV.fetch("REMOTE_DASHBOARD_PORT", "7070").to_i

        # Needed on any address but loopback. `REMOTE_DASHBOARD_TLS_CERT`, `REMOTE_DASHBOARD_TLS_KEY`: paths of PEM files.
        property tls_cert : String? = ENV["REMOTE_DASHBOARD_TLS_CERT"]?.presence
        property tls_key : String? = ENV["REMOTE_DASHBOARD_TLS_KEY"]?.presence

        # The Authority that approved the session, and this app's credentials there, with which it asks whether a token
        # is still good. `REMOTE_DASHBOARD_AUTHORITY`, `REMOTE_DASHBOARD_CLIENT_ID`, `REMOTE_DASHBOARD_CLIENT_SECRET`.
        property authority : String = ENV.fetch("REMOTE_DASHBOARD_AUTHORITY", "")
        property client_id : String = ENV.fetch("REMOTE_DASHBOARD_CLIENT_ID", "")
        setter client_secret : String = ENV.fetch("REMOTE_DASHBOARD_CLIENT_SECRET", "")

        # People who may look at one instance at a time.
        property max_sessions : Int32 = 2

        # A session nobody asked anything of for this long ends; the client opens it again while the approval lasts.
        property idle : Time::Span = 2.minutes

        # How long a drawn page is given again.
        property page_ttl : Time::Span = 10.seconds

        # Also note the line of the app that sent each statement while somebody watches. It walks the stack every time.
        property? call_sites : Bool = false

        # Checks the proof that comes with a token; Authly's when it is loaded.
        setter verifier : Auth::DPoP::Verifier?

        getter? enabled : Bool

        def initialize(@enabled : Bool = ENV["REMOTE_DASHBOARD_ENABLED"]? == "true")
        end

        # Ends every session, and lets nobody in until the process starts again.
        def disable : Nil
          @enabled = false
        end

        def app_name : String
          @app_name || URI.parse(url).host || url
        end

        # :nodoc:
        def client_secret : String
          @client_secret
        end

        # The secret is not for a log.
        def inspect(io : IO) : Nil
          io << "#<Azu::Dev::Remote::Configuration " << url << " on " << host << ':' << port << '>'
        end

        # :nodoc:
        def verifier(instance : String) : Auth::DPoP::Verifier
          @verifier || Auth::DPoP.authly_verifier("#{url}/#{instance}")
        end

        # :nodoc:
        def tls_context : OpenSSL::SSL::Context::Server?
          return unless (cert = tls_cert) && (key = tls_key)
          OpenSSL::SSL::Context::Server.new.tap do |context|
            context.certificate_chain = cert
            context.private_key = key
          end
        end

        # What is wrong with it, as a sentence; nil when the listener may start.
        def problem : String?
          address_problem || listener_problem || authority_problem || verifier_problem
        end

        private def address_problem : String?
          return "REMOTE_DASHBOARD_URL must name this deployment, as https://ledger-production.example.com" unless origin?(url)
          "REMOTE_DASHBOARD_AUTHORITY must be the https address of your Authority" unless origin?(authority)
        end

        private def listener_problem : String?
          address = host == "localhost" ? Socket::IPAddress.new("127.0.0.1", port) : Socket::IPAddress.new(host, port)
          return if address.loopback?
          unless address.private? || address.link_local?
            return "REMOTE_DASHBOARD_HOST is #{host}, which others can reach. Use 127.0.0.1, or a private address with TLS"
          end
          return if tls_cert && tls_key
          "REMOTE_DASHBOARD_HOST is #{host}: set REMOTE_DASHBOARD_TLS_CERT and REMOTE_DASHBOARD_TLS_KEY, or listen on 127.0.0.1"
        rescue Socket::Error
          "REMOTE_DASHBOARD_HOST must be an address of this machine, as 127.0.0.1, not a name: #{host}"
        end

        private def authority_problem : String?
          "REMOTE_DASHBOARD_CLIENT_ID and REMOTE_DASHBOARD_CLIENT_SECRET are missing: the app asks Authority with them whether an approval still holds" if client_id.empty? || client_secret.empty?
        end

        private def verifier_problem : String?
          verifier("boot")
          nil
        rescue ArgumentError
          "add the authly shard (2.3.0 or later) and `require \"authly\"`: it checks the proof of each request"
        end

        # An address without a path. Plain http only for this machine.
        private def origin?(address : String) : Bool
          uri = URI.parse(address)
          return false unless (host = uri.host.presence) && uri.path.empty? && uri.query.nil? && uri.userinfo.nil? && uri.fragment.nil?
          uri.scheme == "https" || (uri.scheme == "http" && host.in?("localhost", "127.0.0.1", "[::1]"))
        rescue URI::Error
          false
        end
      end
    end
  end
end
