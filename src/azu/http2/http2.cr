# HTTP/2 for an Azu app, served by the http2 shard (https://github.com/azutoolkit/http2).
#
# Opt in with `require "azu/http2"` after `require "azu"`, and add the shard to the application's `shard.yml`:
#
# ```yaml
# dependencies:
#   http2:
#     github: azutoolkit/http2
#     version: ~> 0.2.0
# ```
#
# With TLS configured (`SSL_CERT`, `SSL_KEY`) the listener then offers `h2` during the TLS handshake: clients that
# take it are served over HTTP/2, the others over HTTP/1.1 as before, on the same port. Every request goes through the
# same handlers and router. Without TLS nothing changes, unless `config.http2.cleartext = true`.
#
# WebSockets (channels, Spark) stay on HTTP/1.1: a browser opens them on a connection of their own.
require "../../azu"
require "http2/server"
require "./configuration"

module Azu
  module HTTP2
    LOG = ::Log.for("Azu::HTTP2")
  end

  class Configuration
    # What HTTP/2 clients are allowed. See `Azu::HTTP2::Configuration`.
    property http2 : HTTP2::Configuration = HTTP2::Configuration.new

    # The TLS context of the listener, offering HTTP/2 to the clients that ask for it.
    def tls
      context = previous_def
      context.alpn_protocol = "h2" if http2.enabled?
      context
    end

    def check_boot : Nil
      previous_def
      return unless http2.enabled?
      return if tls? || http2.cleartext?
      HTTP2::LOG.info { "HTTP/2 needs TLS (SSL_CERT, SSL_KEY): without it this server speaks HTTP/1.1 only" }
    end
  end

  class App
    def server(handlers : Array(HTTP::Handler) = [] of HTTP::Handler) : HTTP::Server
      http = previous_def(handlers)
      settings = @config.http2
      http.http2 = settings
      http.http2_cleartext = settings.enabled? && settings.cleartext?
      http
    end
  end

  class ThreadedServer
    # As the shard starts its connections: idle ones keep less memory.
    private def serve_client(io : IO) : Nil
      begin_client(io)
    end
  end
end

class HTTP::Server
  # An HTTP/2 connection keeps its own time (`config.http2`): the limits of `config.limits` read the bytes of an
  # HTTP/1 request, so they are taken off it. It still counts against `max_connections` until it closes.
  private def serve_http2(io : IO) : Nil
    Azu::ServerLimits.release(io, http2.write_timeout)
    previous_def
  end
end
