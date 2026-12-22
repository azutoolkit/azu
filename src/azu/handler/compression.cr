require "http/server/handler"
require "compress/gzip"
require "compress/zlib"

module Azu
  module Handler
    # Compresses responses with gzip or deflate when the client accepts it: the standard library's
    # `HTTP::CompressHandler`, except that an event stream (`text/event-stream`) is left alone (compression
    # buffers, so the client would see events late or in batches) and that every response it decides on carries
    # `Vary: Accept-Encoding`. It decides on text (`COMPRESSIBLE`, and answers without a type): images, archives and
    # `woff2` fonts are compressed already, and would only cost time. A part of a file (206) and an answer
    # marked `Cache-Control: no-transform` must reach the client as they are; one known to be shorter than
    # `MINIMUM_SIZE` would hardly get smaller.
    #
    # A compressed page that mixes a secret (a CSRF token, a session id) with text an attacker chooses is open to
    # BREACH: the size of the body leaks the secret byte by byte. Azu's CSRF tokens are random per page (the signed
    # token changes with every issue), which is the usual mitigation; leave the handler out for pages where it is not enough.
    class Compression < HTTP::CompressHandler
      MINIMUM_SIZE = 860
      COMPRESSIBLE = %r{\A\s*(text/|[^;]*[/+](json|xml|javascript|ecmascript|wasm|manifest|x-ndjson|x-www-form-urlencoded|vnd\.ms-fontobject)\s*(;|\z)|font/(ttf|otf|sfnt)|image/bmp)}i

      def call(context : HTTP::Server::Context) : Nil
        context.response.output = Output.new(context.response.output, context)
        call_next(context)
      end

      private class Output < IO
        def initialize(@io : IO, @context : HTTP::Server::Context)
          @checked = false
        end

        def read(slice : Bytes)
          raise NotImplementedError.new("read")
        end

        def write(slice : Bytes) : Nil
          check_output unless @checked
          @io.write(slice)
        end

        # A flush before the first write may have put the headers on the wire: the decision is made.
        def flush
          @checked = true
          @io.flush
        end

        def close
          @io.close
        end

        private def check_output : Nil
          @checked = true
          response = @context.response
          return unless compressible?(response)

          # Compressed or not, the body depends on what the client accepts: a cache must not serve one client's to another
          Vary.add(response.headers, "Accept-Encoding")
          accepted = @context.request.headers
          if Negotiation.accepts_encoding?(accepted, "gzip")
            compress("gzip") { |io| Compress::Gzip::Writer.new(io, sync_close: true) }
          elsif Negotiation.accepts_encoding?(accepted, "deflate")
            compress("deflate") { |io| Compress::Zlib::Writer.new(io, sync_close: true) }
          end
        end

        private def compressible?(response : HTTP::Server::Response) : Bool
          headers = response.headers
          return false if headers.has_key?("Content-Encoding") || headers.has_key?("Content-Range")
          return false if headers["Cache-Control"]?.try(&.downcase.includes?("no-transform"))
          return false if headers["Content-Length"]?.try(&.to_i64?).try(&.<(MINIMUM_SIZE))
          return true unless type = headers["Content-Type"]?
          !type.starts_with?("text/event-stream") && COMPRESSIBLE.matches?(type)
        end

        private def compress(encoding : String, & : IO -> IO) : Nil
          @context.response.headers["Content-Encoding"] = encoding
          @context.response.headers.delete("Content-Length")
          @io = yield @io
        end
      end
    end
  end
end
