require "openssl"
require "socket"
require "uri"
require "../../../azu"
require "./approvals"
require "./oauth_approvals"
require "./signed_approvals"

module Azu
  module Dev
    module Remote
      # The private listener and who decides about it (`config.remote_dashboard`).
      #
      # It is on only when the app requires this file and the process has `REMOTE_DASHBOARD_PEOPLE` or
      # `REMOTE_DASHBOARD_ENABLED=true`: code alone does not turn it on. Any other value of the latter keeps it off.
      class Configuration
        # The name of this deployment: what an approval is for, and what a proof is signed for. Nothing needs to answer
        # there. Give production and staging different ones, or an approval for one opens the other. `REMOTE_DASHBOARD_URL`.
        property url : String = ENV.fetch("REMOTE_DASHBOARD_URL", "")

        # What the page calls the app, the host of `url` when not set.
        property app_name : String? = ENV["REMOTE_DASHBOARD_APP"]?.presence

        # An address of this machine, never a public one. `REMOTE_DASHBOARD_HOST`, `REMOTE_DASHBOARD_PORT`.
        property host : String = ENV.fetch("REMOTE_DASHBOARD_HOST", "127.0.0.1")
        property port : Int32 = ENV.fetch("REMOTE_DASHBOARD_PORT", "7070").to_i

        # Needed on any address but loopback. `REMOTE_DASHBOARD_TLS_CERT`, `REMOTE_DASHBOARD_TLS_KEY`: paths of PEM files.
        property tls_cert : String? = ENV["REMOTE_DASHBOARD_TLS_CERT"]?.presence
        property tls_key : String? = ENV["REMOTE_DASHBOARD_TLS_KEY"]?.presence

        # Who decides (`signed`, `oauth`, or your own). With `REMOTE_DASHBOARD_ISSUER` in the environment it is that OAuth server,
        # with `REMOTE_DASHBOARD_PEOPLE`, or `REMOTE_DASHBOARD_ASKERS`, and `REMOTE_DASHBOARD_APPROVERS` it is the people listed there.
        property approvals : Approvals?

        # What may be changed from the dashboard, by the names in `Changes::KINDS`; nothing by default. Each change is signed by
        # a person and recorded. `REMOTE_DASHBOARD_EDIT`, as `tasks,flags`.
        property edit : Array(String) = ENV.fetch("REMOTE_DASHBOARD_EDIT", "").split(',').map(&.strip).reject(&.empty?).uniq!

        # People who may look at one instance at a time.
        property max_sessions : Int32 = 2

        # A session nobody asked anything of for this long ends; the client opens it again while the approval lasts.
        property idle : Time::Span = 2.minutes

        # How long a drawn page is given again.
        property page_ttl : Time::Span = 10.seconds

        # Also note the line of the app that sent each statement while somebody watches. It walks the stack every time.
        property? call_sites : Bool = false

        getter? enabled : Bool

        def initialize(@enabled : Bool = Configuration.switched_on?)
          ENV["REMOTE_DASHBOARD_ISSUER"]?.presence.try { |issuer| oauth(issuer) }
          SignedApprovals.from_env(self).try { |approvals| @approvals = approvals }
        end

        # Approvals that a person on your list signs with their SSH key. See `SignedApprovals`.
        def signed(& : SignedApprovals ->) : Nil
          approvals = SignedApprovals.new(self)
          yield approvals
          @approvals = approvals
        end

        # Approvals of an OAuth server, such as Authority. See `OAuthApprovals`.
        def oauth(issuer : String, client_id : String = ENV.fetch("REMOTE_DASHBOARD_CLIENT_ID", ""), client_secret : String = ENV.fetch("REMOTE_DASHBOARD_CLIENT_SECRET", "")) : Nil
          @approvals = OAuthApprovals.new(self, issuer, client_id, client_secret)
        end

        protected def self.switched_on? : Bool
          switch = ENV["REMOTE_DASHBOARD_ENABLED"]?.presence
          switch ? switch == "true" : !ENV[SignedApprovals::PEOPLE]?.presence.nil?
        end

        # Ends every session, and lets nobody in until the process starts again.
        def disable : Nil
          @enabled = false
        end

        def app_name : String
          @app_name || URI.parse(url).host || url
        end

        def inspect(io : IO) : Nil
          io << "#<Azu::Dev::Remote::Configuration " << url << " on " << host << ':' << port << '>'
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
          address_problem || listener_problem || approvals_problem || edit_problem
        end

        private def address_problem : String?
          "REMOTE_DASHBOARD_URL must name this deployment, as https://ledger-production.example.com" unless Configuration.origin?(url)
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

        private def approvals_problem : String?
          approvals = @approvals || return "say who may look with #{SignedApprovals::PEOPLE}, or say who may approve: `config.remote_dashboard.signed { |people| ... }`"
          approvals.problem
        end

        private def edit_problem : String?
          return if edit.empty?
          if unknown = edit.find { |kind| !Changes::KINDS.includes?(kind) }
            return "REMOTE_DASHBOARD_EDIT takes #{Changes::KINDS.join(", ")} (got #{unknown.inspect})"
          end
          "REMOTE_DASHBOARD_EDIT needs people who can sign a change: #{SignedApprovals::PEOPLE}, or `config.remote_dashboard.signed`" unless approvals.try(&.edits?)
        end

        # :nodoc:
        #
        # An address without a path. Plain http only for this machine.
        def self.origin?(address : String) : Bool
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
