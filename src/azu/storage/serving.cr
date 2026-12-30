require "../signed_token"

module Azu
  module Storage
    # The app that gives files to who has their address: mount it once, where the addresses shall start.
    #
    # ```
    # Azu::App.default.routes { mount Azu::Storage.app, at: "/files" }
    # ```
    #
    # It asks nobody to sign in: an address is signed (`STORAGE_SECRET`), and who has one may read the file, as with the
    # addresses of S3. *host* is the app whose files these are.
    def self.app(host : Azu::Configuration = Azu.current_config) : App
      host.storage.serving ||= App.new.tap do |app|
        app.config.storage = host.storage
        app.config.env = host.env
        app.routes { ROUTES.each { |path, handler| get path, handler, public: true } }
      end
    end

    # :nodoc:
    # What `app` answers. `azu/storage/cql` adds its own.
    ROUTES = [] of {String, HTTP::Handler}

    # :nodoc:
    # The path of *claims* where the app is mounted. The token is a parameter and not a part of the path, so that logs
    # leave it out (`Env.redact_url`).
    def self.signed_path(path : String, kind : String, claims, expires_in : Time::Span?) : String
      app = config.serving
      raise ServiceError.new("Files have no addresses yet: mount Azu::Storage.app in your routes") unless app && app.router.mounted_as
      "#{app.router.mount_prefix}#{path}?token=#{SignedToken.sign(kind, claims, expires_in, config.secret)}"
    end

    # :nodoc:
    # Answers an address: reads its token, and says "not found" for one that is wrong or expired as for a file that is gone.
    abstract class Server
      include HTTP::Handler

      def call(context : HTTP::Server::Context) : Nil
        serve(context, claims(context.request))
      rescue SignedToken::Invalid | NotFound | JSON::ParseException
        clear(context.response)
        raise Response::NotFound.new(context.request.path)
      rescue ex : ServiceError
        clear(context.response)
        Log.warn { ex.message.to_s }
        raise Response::ExternalServiceError.new("Storage", "The file cannot be read at the moment")
      end

      protected abstract def kind : String
      protected abstract def serve(context : HTTP::Server::Context, claims : JSON::Any) : Nil

      private def claims(request : HTTP::Request) : JSON::Any
        SignedToken.verify(kind, request.query_params["token"]? || "", Storage.config.secret)
      end

      # What was said about the file is wrong for the error page.
      private def clear(response : HTTP::Server::Response) : Nil
        return if response.@wrote_headers
        response.status = :ok
        {"Content-Length", "Content-Type", "Content-Range", "Content-Disposition", "Cache-Control", "ETag", "Accept-Ranges"}.each { |name| response.headers.delete(name) }
      end
    end

    # :nodoc:
    # The addresses of a `Service::Local`.
    class FileServer < Server
      KIND = "storage-file"

      record Claims, service : String, key : String, filename : String, disposition : String, content_type : String? do
        include JSON::Serializable
      end

      protected def kind : String
        KIND
      end

      protected def serve(context : HTTP::Server::Context, claims : JSON::Any) : Nil
        file = Claims.from_json(claims.to_json)
        service = Storage.config[file.service]?
        raise NotFound.new("Not a service of this app") unless service.is_a?(Service::Local)
        # Whoever got the address may keep the file a while, and nobody in between
        Delivery.new(service, file.key, service.size(file.key), file.filename, file.content_type || "application/octet-stream",
          file.disposition, "private, max-age=300").call(context)
      end
    end

    ROUTES << {"/file", FileServer.new.as(HTTP::Handler)}
  end
end
