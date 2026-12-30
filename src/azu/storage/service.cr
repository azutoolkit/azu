module Azu
  module Storage
    # What a browser needs to send a file to the service itself: a `PUT` of the bytes to *url* with these *headers*. The
    # address works for the length, the type and the checksum it was made for, and nothing else.
    record DirectUpload, url : String, headers : Hash(String, String)

    # :nodoc:
    # Reports one operation on a file of *service* to `Instrumentation.on_storage`. The block answers how many bytes there
    # were.
    def self.observe(operation : String, service : String, & : -> Int64?) : Nil
      started = Clock.instant
      begin
        bytes = yield
      rescue ex
        # Who read the file through the app has left: nothing went wrong here
        report(operation, service, nil, ex.is_a?(HTTP::Server::ClientError) ? nil : ex.class.name, started)
        raise ex
      end
      report(operation, service, bytes, nil, started)
    end

    private def self.report(operation : String, service : String, bytes : Int64?, error : String?, started : Time::Instant) : Nil
      return unless Instrumentation.storage?
      Instrumentation.report_storage(Instrumentation::StorageEvent.new(operation, service, bytes, error, Clock.instant - started))
    end

    # Where files are kept. A file has a key (`Storage.generate_key`) and content; its name, its type and who it belongs
    # to are for the application to remember.
    abstract class Service
      # How the application refers to it, `config.storage["archive"]`: what a record of a file has to keep.
      property name : String { self.class.name.split("::").last.downcase }

      # Reads *io* to its end and keeps it as *key*, replacing what was there. A reader sees the old file or the new
      # one, never a part. Raises `IntegrityError` when *checksum* (`Storage.checksum`) is not the content's.
      abstract def upload(key : String, io : IO, checksum : String? = nil, content_type : String? = nil) : Nil

      # Gives the content in chunks, or only the bytes in *range* (`0..99`, both included, within the file). A chunk is
      # good until the block returns. Raises `NotFound`.
      abstract def download(key : String, range : Range(Int64, Int64)? = nil, &block : Bytes ->) : Nil

      # A file that is not there is no error.
      abstract def delete(key : String) : Nil

      abstract def exist?(key : String) : Bool

      # An address that gives the file to who has it, for *expires_in*. With *disposition* `"attachment"` the browser
      # saves it as *filename*.
      def url(key : String, expires_in : Time::Span, filename : String, disposition : String = "inline", content_type : String? = nil) : String
        raise ServiceError.new("The #{name} service has no addresses")
      end

      # Where a browser may put one file of exactly this type, length and checksum, for *expires_in*.
      def url_for_direct_upload(key : String, expires_in : Time::Span, content_type : String, content_length : Int64, checksum : String) : DirectUpload
        raise ServiceError.new("The #{name} service takes no file from a browser")
      end

      # :nodoc:
      # A browser has put the file of *key* here without `upload`.
      def received(key : String, content_type : String?) : Nil
      end

      # The whole content at once, for a file known to be small.
      def read(key : String) : Bytes
        content = IO::Memory.new
        download(key) { |chunk| content.write(chunk) }
        content.to_slice
      end

      # Whether files outlive the process. `Configuration#check_boot` refuses a strict environment without.
      def durable? : Bool
        true
      end

      # Reports one operation to `Instrumentation.on_storage`. The block answers how many bytes went through.
      protected def observe(operation : String, & : -> Int64?) : Nil
        Storage.observe(operation, name) { yield }
      end

      # `observe` for a download: counts what *block* is given.
      protected def observe_download(block : Bytes ->, & : (Bytes ->) ->) : Nil
        observe("download") do
          bytes = 0_i64
          yield ->(chunk : Bytes) { bytes += chunk.size; block.call(chunk) }
          bytes
        end
      end

      protected def verify!(actual : String, expected : String?) : Nil
        raise IntegrityError.new("The file does not match its checksum") if expected && expected != actual
      end

      protected def missing! : NoReturn
        raise NotFound.new("The #{name} service has no such file")
      end

      protected def check_range!(range : Range(Int64, Int64)) : Nil
        raise ArgumentError.new("A range has both ends, both included: 0..99") if range.exclusive? || range.begin < 0 || range.end < range.begin
      end

      # Their settings can hold a key.
      def inspect(io : IO) : Nil
        io << "#<" << self.class.name << ' ' << name << '>'
      end

      def to_s(io : IO) : Nil
        inspect(io)
      end

      # The services a module of its own adds, by the scheme `STORAGE_URL` names them with.
      SCHEMES = {} of String => Proc(URI, Service)
      # Those that come with Azu, for the error that says what to require.
      OPTIONAL = %w[s3 gcs]

      # Makes `STORAGE_URL=scheme://...` build a service. An `ArgumentError` the block raises becomes the boot error; do
      # not quote the address in it.
      def self.register(scheme : String, &block : URI -> Service) : Nil
        SCHEMES[scheme] = block
      end
    end
  end
end
