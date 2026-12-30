require "base64"
require "digest/md5"
require "../../azu"
require "./service"
require "./service/local"
require "./service/disk"
require "./service/memory"
require "./service/mirror"
require "./configuration"
require "./delivery"
require "./serving"

module Azu
  # Files: opt in with `require "azu/storage"`. `require "azu"` alone does not load it.
  #
  # * `Azu::Storage::Service`: where files are kept: `Service::Disk`, `Service::Memory` (specs) and `Service::Mirror`;
  # * `require "azu/storage/s3"` adds `Service::S3` (Amazon S3, Cloudflare R2, MinIO), `require "azu/storage/gcs"`
  #   `Service::GCS` (Google Cloud Storage);
  # * `config.storage` (`STORAGE_URL`) says which one the app uses.
  #
  # Files are read and written in chunks: the size of a file does not decide how much memory it takes.
  # See docs/reference/api/storage.md.
  module Storage
    Log = ::Log.for("azu.storage")

    # How much is read from a file at a time.
    CHUNK = 64 * 1024

    # Messages name the service and what went wrong, never a key, a file name or an address.
    class Error < Exception
    end

    # There is no file with this key.
    class NotFound < Error
    end

    # What arrived does not match the checksum given with it. Nothing was kept.
    class IntegrityError < Error
    end

    # A key that is not made of `KEY`'s characters.
    class InvalidKey < Error
    end

    # The service refused, or could not do it. `retry?`: it was busy or could not be reached, so trying again can help.
    class ServiceError < Error
      getter? retry : Bool

      def initialize(message : String, @retry : Bool = false, cause : Exception? = nil)
        super(message, cause)
      end
    end

    # Letters, digits, `.`, `_` and `-`, in parts separated by `/` that start with a letter or a digit.
    KEY          = /\A[A-Za-z0-9][A-Za-z0-9._-]*(?:\/[A-Za-z0-9][A-Za-z0-9._-]*)*\z/
    MAX_KEY_SIZE = 200

    def self.config : Configuration
      Azu.current_config.storage
    end

    # The app's service.
    def self.service : Service
      config.service
    end

    # A new key nobody can guess: 28 lowercase letters and digits, which every file system tells apart.
    def self.generate_key : String
      alphabet = "0123456789abcdefghijklmnopqrstuvwxyz"
      String.build(28) { |io| 28.times { io << alphabet[Random::Secure.rand(36)] } }
    end

    # :nodoc:
    def self.check_key!(key : String) : Nil
      raise InvalidKey.new("The key of a file is at most #{MAX_KEY_SIZE} letters, digits and ._-/") if key.bytesize > MAX_KEY_SIZE || !key.matches?(KEY) || key.includes?("..")
    end

    # The checksum services compare: the MD5 of the content in Base64, as the `Content-MD5` header has it. It finds a
    # file that broke on the way; it is no proof of who wrote it.
    def self.checksum(io : IO) : String
      digest = Digest::MD5.new
      digest.update(io)
      Base64.strict_encode(digest.final)
    end

    # :ditto:
    def self.checksum(content : String | Bytes) : String
      Digest::MD5.base64digest(content)
    end

    # What a browser shows without running anything of the file's.
    INLINE = /\A(?:image\/(?:png|jpeg|gif|webp|avif|bmp|x-icon|vnd\.microsoft\.icon)|(?:audio|video)\/[a-z0-9.+-]+|application\/pdf|text\/plain)\z/

    # `"inline"` only for a type of `INLINE`: HTML, SVG and types nobody knows are saved instead of shown, since they would
    # run their scripts at the address they are served from.
    def self.safe_disposition(wanted : String, content_type : String) : String
      wanted == "inline" && content_type.matches?(INLINE) ? "inline" : "attachment"
    end

    # A `Content-Disposition` header for *filename*, any Unicode included, that a quote or a line break cannot leave.
    def self.content_disposition(disposition : String, filename : String) : String
      raise ArgumentError.new("A disposition is inline or attachment") unless disposition.in?("inline", "attachment")
      ascii = filename.gsub { |char| char.ascii? && !char.control? && !char.in?('"', '\\', '%', '/', ';') ? char : '_' }
      %(#{disposition}; filename="#{ascii}"; filename*=UTF-8''#{URI.encode_www_form(filename.scrub, space_to_plus: false).gsub('*', "%2A")})
    end
  end
end
