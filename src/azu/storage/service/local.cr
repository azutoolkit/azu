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

        # A path of this app too, `/files/upload?token=...`, that takes this one file.
        def url_for_direct_upload(key : String, expires_in : Time::Span, content_type : String, content_length : Int64, checksum : String) : DirectUpload
          Storage.check_key!(key)
          raise ArgumentError.new("The length of a file is not negative") if content_length < 0
          claims = UploadServer::Claims.new(name, key, content_type, content_length, checksum)
          DirectUpload.new(Storage.signed_path("/upload", UploadServer::KIND, claims, expires_in), {"Content-Type" => content_type})
        end
      end
    end
  end
end
