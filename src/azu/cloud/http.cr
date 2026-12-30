require "http/client"
require "openssl"
require "socket"
require "uri"
require "../../azu"

module Azu
  # What the opt-in modules that talk to a cloud provider share: HTTPS requests (`Http`) and AWS signatures (`SigV4`).
  # Loaded by the modules that need it, never by `require "azu"`.
  module Cloud
    # The provider could not be reached, broke off or did not answer in time. Whether it did the work is not known.
    class Unavailable < Exception
    end

    # The server's certificate was not accepted, so nothing was sent to it.
    class Untrusted < Exception
    end

    # One HTTPS request on a connection of its own: certificates are checked, no redirect is followed (a signature or a
    # key must not travel to another host), answers are not decompressed, and it ends when nothing moves for *silence* or,
    # with a *deadline*, when that is over.
    #
    # Bodies stream: an `IO` is sent in chunks with the `Content-Length` of the headers, and the block reads the answer
    # from `response.body_io`. What the block raises passes unchanged.
    class Http
      def initialize(@connect_timeout : Time::Span = 10.seconds, @silence : Time::Span = 30.seconds, @deadline : Time::Span? = nil)
      end

      # Raises `Unavailable` or `Untrusted`. *tls* is for specs.
      def exec(method : String, uri : URI, headers : HTTP::Headers = HTTP::Headers.new, body : HTTP::Client::BodyType = nil,
               tls : OpenSSL::SSL::Context::Client? = nil, & : HTTP::Client::Response -> T) : T forall T
        headers = headers.dup
        headers["Host"] ||= Http.host_header(uri)
        headers["User-Agent"] ||= "azu"
        headers["Connection"] = "close"
        outside = false
        timed_out = false
        done = ::Channel(Nil).new
        begin
          socket = connect(uri)
          watch(socket, done) { timed_out = true }
          # Not `HTTP::Client`: it takes a socket it is given for one that is reused, and may then send a request twice.
          request = HTTP::Request.new(method, uri.request_target, headers, body)
          io = secure(socket, uri, tls)
          request.to_io(io)
          io.flush
          HTTP::Client::Response.from_io?(io, ignore_body: request.ignore_body?, decompress: false) do |response|
            raise IO::EOFError.new("The server closed the connection") unless response
            outside = true
            value = yield response
            outside = false
            return value
          end
          raise IO::EOFError.new("The headers of the answer ended early")
        rescue ex
          # A connection the deadline shut reads like one that ended, also in the block.
          raise Unavailable.new("#{uri.host} did not answer in time", cause: ex) if timed_out || ex.is_a?(IO::TimeoutError)
          raise ex if outside && (ex.is_a?(File::Error) || !ex.is_a?(IO::Error | OpenSSL::Error))
          raise Untrusted.new("The certificate of #{uri.host} was not accepted", cause: ex) if untrusted?(ex)
          raise Unavailable.new("#{uri.host} could not be reached, or broke off (#{ex.class.name.split("::").last})", cause: ex)
        ensure
          done.close
          close(socket)
        end
      end

      # As the browser and the signature write it: the port only when it is not the scheme's own.
      def self.host_header(uri : URI) : String
        port = uri.port
        port.nil? || port == URI.default_port(uri.scheme.to_s) ? uri.host.to_s : "#{uri.host}:#{port}"
      end

      def self.port(uri : URI) : Int32
        uri.port || URI.default_port(uri.scheme.to_s) || raise ArgumentError.new("An address starts with https:// or http://")
      end

      private def connect(uri : URI) : TCPSocket
        socket = TCPSocket.new(uri.hostname.to_s, Http.port(uri), @connect_timeout, @connect_timeout)
        socket.read_timeout = socket.write_timeout = @silence
        socket.sync = false
        socket
      end

      private def secure(socket : TCPSocket, uri : URI, context : OpenSSL::SSL::Context::Client?) : IO
        return socket unless uri.scheme == "https"
        OpenSSL::SSL::Socket::Client.new(socket, context: context || OpenSSL::SSL::Context::Client.new, sync_close: true, hostname: uri.hostname.to_s.rchop('.'))
      end

      private def untrusted?(ex : Exception) : Bool
        ex.is_a?(OpenSSL::SSL::Error) && ex.message.to_s.matches?(/verif|certificate|hostname/i)
      end

      private def watch(socket : TCPSocket, done : ::Channel(Nil), &expired : ->) : Nil
        return unless deadline = @deadline
        Azu.spawn_scoped("azu-cloud-deadline") do
          select
          when done.receive?
          when timeout(deadline)
            expired.call
            shut(socket)
          end
        end
      end

      # Ends reads and writes that wait; the owner closes the socket.
      private def shut(socket : TCPSocket) : Nil
        socket.close_write
        socket.close_read
      rescue IO::Error
        # It is closed already.
      end

      # Only the socket: a goodbye over TLS could wait for the other side.
      private def close(socket : TCPSocket?) : Nil
        socket.try(&.close)
      rescue IO::Error
        # Something unsent could not be sent any more.
      end
    end
  end
end
