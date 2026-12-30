module Azu
  module Storage
    abstract class Service
      # What the services without addresses of their own share: this app answers for their files, at the place where
      # `Storage.app` is mounted.
      module Local
        # The size of the file in bytes. Raises `NotFound`.
        abstract def size(key : String) : Int64

        # A path of this app, `/files/file?token=...`: `config.absolute_url` makes a whole address of it.
        def url(key : String, expires_in : Time::Span, filename : String, disposition : String = "inline", content_type : String? = nil) : String
          Storage.check_key!(key)
          Storage.signed_path("/file", FileServer::KIND, FileServer::Claims.new(name, key, filename, disposition, content_type), expires_in)
        end
      end
    end
  end
end
