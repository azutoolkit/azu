module Azu
  module Storage
    class Blob
      # A path of this app that goes on to where the file is, `/files/blob?token=...`. It stays good, or until *expires_in*
      # has passed. For pages: the file does not go through the app when its service has addresses of its own.
      def redirect_path(disposition : String = "inline", expires_in : Time::Span? = nil) : String
        Storage.signed_path("/blob", RedirectServer::KIND, BlobServer::Claims.new(id!, disposition), expires_in)
      end

      # A path of this app that gives the file itself, for a CDN in front of the app or a bucket no browser may reach.
      def proxy_path(disposition : String = "inline", expires_in : Time::Span? = nil) : String
        Storage.signed_path("/proxy", ProxyServer::KIND, BlobServer::Claims.new(id!, disposition), expires_in)
      end
    end

    # :nodoc:
    abstract class BlobServer < Server
      record Claims, id : Int64, disposition : String do
        include JSON::Serializable
      end

      protected def serve(context : HTTP::Server::Context, claims : JSON::Any) : Nil
        serve(context, find(claims), claims["disposition"].as_s)
      end

      # The blob an address is for.
      protected def find(claims : JSON::Any) : Blob
        Blob.find?(claims["id"].as_i64) || raise NotFound.new("There is no such blob")
      end

      protected abstract def serve(context : HTTP::Server::Context, blob : Blob, disposition : String) : Nil
    end

    # :nodoc:
    class RedirectServer < BlobServer
      KIND = "storage-redirect"
      # How long the address it answers with is good, and for how long a browser may go there without asking again.
      ADDRESS   = 5.minutes
      REMEMBERS = 4.minutes

      protected def kind : String
        KIND
      end

      protected def serve(context : HTTP::Server::Context, blob : Blob, disposition : String) : Nil
        context.response.headers["Location"] = blob.url(ADDRESS, disposition)
        context.response.headers["Cache-Control"] = "private, max-age=#{REMEMBERS.total_seconds.to_i}"
        context.response.status = :found
      end
    end

    # :nodoc:
    class ProxyServer < BlobServer
      KIND = "storage-proxy"

      protected def kind : String
        KIND
      end

      protected def serve(context : HTTP::Server::Context, blob : Blob, disposition : String) : Nil
        Delivery.new(blob.service, blob.key, blob.byte_size, blob.filename, blob.content_type, disposition,
          Storage.config.proxy_cache_control, %("#{blob.checksum}")).call(context)
      end
    end

    ROUTES << {"/blob", RedirectServer.new.as(HTTP::Handler)}
    ROUTES << {"/proxy", ProxyServer.new.as(HTTP::Handler)}
  end
end
