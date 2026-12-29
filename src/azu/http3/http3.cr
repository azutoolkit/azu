# HTTP/3 for an Azu app, served by the http3 shard (https://github.com/azutoolkit/http3). **Experimental.**
#
# Opt in with `require "azu/http3"` after `require "azu"`, add the shard to the application's `shard.yml`:
#
# ```yaml
# dependencies:
#   http3:
#     github: azutoolkit/http3
#     version: ~> 0.1.2
# ```
#
# and turn it on: `HTTP3_ENABLED=true`, or `config.http3.enabled = true`. The app then also listens on UDP, on the
# port of its TLS listener, and tells HTTP/1.1 and HTTP/2 clients about it with an `Alt-Svc` header. Every request
# goes through the same handlers and router.
#
# HTTP/3 needs TLS (`SSL_CERT`, `SSL_KEY`) and a program linked to OpenSSL 3.5 or newer: `App#start` raises
# `Configuration::BootError` without them. WebSockets (channels, Spark) stay on HTTP/1.1.
require "../../azu"
require "http3"
require "./configuration"

module Azu
  module HTTP3
    LOG = ::Log.for("Azu::HTTP3")

    # Tells the clients of the TCP listener that the origin speaks HTTP/3 (RFC 7838).
    class AltSvc
      include HTTP::Handler

      def initialize(@app : App)
      end

      def call(context : HTTP::Server::Context)
        if (value = @app.alt_svc) && !context.request.version.starts_with?("HTTP/3")
          context.response.headers["Alt-Svc"] = value unless context.response.headers.has_key?("Alt-Svc")
        end
        call_next(context)
      end
    end
  end

  class Configuration
    # What HTTP/3 clients are allowed. See `Azu::HTTP3::Configuration`.
    property http3 : HTTP3::Configuration = HTTP3::Configuration.new

    def check_boot : Nil
      previous_def
      return unless http3.enabled?
      raise BootError.new("HTTP/3 needs TLS: set SSL_CERT and SSL_KEY, or turn it off (HTTP3_ENABLED=false)") unless tls?
      unless ::HTTP3::Server.available?
        raise BootError.new("HTTP/3 needs OpenSSL 3.5 or newer: this program is linked to #{LibSSL::OPENSSL_VERSION}. " \
                            "Build against a newer OpenSSL, or turn it off (HTTP3_ENABLED=false)")
      end
    end
  end

  class App
    @http3 : ::HTTP3::Server?
    @http3_handler : (HTTP::Handler | HTTP::Handler::HandlerProc)?
    @http3_closed : ::Channel(Nil)?
    @alt_svc : String?

    # The HTTP/3 server of a started app; nil when HTTP/3 is off.
    def http3 : ::HTTP3::Server?
      @http3
    end

    # The UDP address HTTP/3 is served on; nil when it is off, and before `start` has bound it.
    getter http3_address : Socket::IPAddress?

    # The `Alt-Svc` value that names the HTTP/3 listener; nil when there is none. `clear` when it failed: clients
    # forget it, instead of trying a dead port for as long as they were told to remember it.
    def alt_svc : String?
      @alt_svc
    end

    def dispatcher(handlers : Array(HTTP::Handler) = [] of HTTP::Handler) : HTTP::Handler
      chain = previous_def(handlers)
      return chain unless @config.http3.enabled?
      announcer = HTTP3::AltSvc.new(self)
      announcer.next = chain
      announcer
    end

    def server(handlers : Array(HTTP::Handler) = [] of HTTP::Handler) : HTTP::Server
      http = previous_def(handlers)
      @http3_handler = http.@processor.@handler
      http
    end

    private def bind(http : HTTP::Server) : Nil
      previous_def(http)
      bind_http3(http) if @config.http3.enabled?
    end

    private def bind_http3(http : HTTP::Server) : Nil
      settings = @config.http3
      handler = @http3_handler || raise "HTTP/3 has no handler: the server was not built by App#server"
      tcp = http.addresses.first?.as?(Socket::IPAddress)
      port = settings.port || tcp.try(&.port) || @config.port

      server = ::HTTP3::Server.new(@config.tls, handler, settings, settings.secret_bytes)
      server.quic.retry = settings.retry
      server.quic.max_connections = settings.max_connections
      address = server.bind(@config.host, port)

      @http3 = server
      @http3_address = address
      @alt_svc = %(h3=":#{settings.advertised_port || address.port}"; ma=#{settings.alt_svc_max_age.total_seconds.to_i})
      spawn(name: "azu-http3") do
        server.listen
      rescue ex
        HTTP3::LOG.error(exception: ex) { "The HTTP/3 server failed" }
      ensure
        http3_stopped(server)
      end
      HTTP3::LOG.info { "HTTP/3 (experimental) on udp://#{address}" }
    end

    private def http3_stopped(server : ::HTTP3::Server) : Nil
      # the app stopped it itself
      return unless @http3.same?(server)
      @alt_svc = "clear"
      @http3_address = nil
      HTTP3::LOG.error { "HTTP/3 is no longer served: clients are told to use HTTP/1.1 or HTTP/2 until the app restarts" }
    end

    private def bring_up(http : HTTP::Server, handlers : Array(HTTP::Handler)) : Nil
      previous_def(http, handlers)
    rescue e
      # nothing stays bound after a start that failed
      if server = @http3
        @http3 = nil
        @alt_svc = nil
        @http3_address = nil
        server.close(Time::Span.zero)
      end
      raise e
    end

    # Also tells HTTP/3 clients to go away: their requests in flight get `config.shutdown_timeout`, as the others.
    protected def close_server : Nil
      previous_def
      server = @http3 || return
      @http3 = nil
      @alt_svc = nil
      @http3_address = nil
      closed = @http3_closed = ::Channel(Nil).new(1)
      timeout = @config.shutdown_timeout
      spawn(name: "azu-http3-close") do
        server.close(timeout)
      ensure
        closed.send(nil)
      end
    end

    private def serve(handlers : Array(HTTP::Handler), signals : Bool) : Nil
      previous_def(handlers, signals)
    ensure
      # the HTTP/3 connections are told why they end before the program does
      @http3_closed.try(&.receive)
    end
  end
end

class HTTP3::Response
  # :nodoc:
  #
  # Tells the client that the response is not whole (see `HTTP::Server::Response#abort`).
  def abort : Nil
    @stream.reset(Code::INTERNAL_ERROR.value)
  rescue IO::Error | QUIC::Error
    # The connection is gone already
  end
end
