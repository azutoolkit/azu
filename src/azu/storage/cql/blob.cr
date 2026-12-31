module Azu
  module Storage
    # One kept file: a row that says what it is called, what it is and which service has it. Load it with
    # `require "azu/storage/cql"`.
    class Blob
      include ::CQL::ActiveRecord::Model(Int64)
      db_context table: :azu_storage_blobs

      property id : Int64?
      # Where the service keeps it. Made here, never by a visitor.
      property key : String
      # The name to show. It is what a visitor sent, without its directories: escape it like any other input.
      property filename : String
      # What the visitor's browser or the name says it is, which nobody checked.
      property content_type : String
      property metadata : JSON::Any = JSON::Any.new({} of String => JSON::Any)
      # `config.storage[service_name]` has the file, also when the app's own service is another one by now.
      property service_name : String
      property byte_size : Int64
      # As `Storage.checksum`.
      property checksum : String
      property created_at : Time

      def initialize(@key : String, @filename : String, @content_type : String, @service_name : String, @byte_size : Int64, @checksum : String, @metadata : JSON::Any, @created_at : Time)
      end

      # :nodoc:
      def self.bind(schema : ::CQL::Schema) : Nil
        # Without `self` this is the macro of the same name
        self.db_context(schema: schema) # ameba:disable Style/RedundantSelf
      end

      # Keeps the content of *io* and its row. The file is deleted again when the row cannot be written, or when the
      # transaction around this rolls back.
      def self.upload!(io : IO, filename : String, content_type : String? = nil, metadata : JSON::Any? = nil, service : Service = Storage.service) : Blob
        filename = clean(filename)
        content_type = type_of(content_type, filename)
        measured = Measured.new(io)
        key = Storage.generate_key
        service.upload(key, measured, content_type: content_type)
        begin
          blob = new(key, filename, content_type, service.name, measured.size, measured.checksum, metadata || JSON::Any.new({} of String => JSON::Any), Clock.now)
          blob.save!
          schema.on_rollback { service.delete(key) }
          blob
        rescue ex
          discard(service, key)
          raise ex
        end
      end

      # The service that has the file.
      def service : Service
        Storage.config[service_name]
      end

      def download(range : Range(Int64, Int64)? = nil, &block : Bytes ->) : Nil
        service.download(key, range, &block)
      end

      # The whole content at once, for a file known to be small.
      def read : Bytes
        service.read(key)
      end

      # A signed address that gives the file to who has it: the provider's, or for the disk a path of this app. A type that
      # could run scripts is always an attachment.
      def url(expires_in : Time::Span = 5.minutes, disposition : String = "attachment") : String
        service.url(key, expires_in, filename, Storage.safe_disposition(disposition, content_type), content_type)
      end

      # Deletes the row, and the file once that is committed. Does nothing and answers false while the blob is attached to
      # a record.
      def purge : Bool
        place, file = service, key
        forget { |schema| schema.on_commit { place.delete(file) } }
      end

      # Yields the blobs nothing is attached to that were made longer ago than *older_than*, oldest first. A younger one may
      # be waiting for its form to be sent.
      def self.each_unattached(older_than : Time::Span = 2.days, batch : Int32 = 100, & : Blob ->) : Nil
        before, last = Clock.now - older_than, 0_i64
        loop do
          blobs = unattached.where { (id > last) & (created_at < before) }.order_by(id: :asc).limit(batch).all
          blobs.each { |blob| yield blob }
          break if blobs.size < batch
          last = blobs.last.id!
        end
      end

      private def self.unattached
        where("NOT EXISTS (SELECT 1 FROM #{Attachment.table} a WHERE a.blob_id = #{table}.id)")
      end

      # :nodoc:
      # What the development dashboard shows.
      def self.kept : Instrumentation::StorageKept
        Instrumentation::StorageKept.new(count.to_i64, sum(:byte_size).to_i64, unattached.count.to_i64, VariantRecord.count.to_i64)
      end

      # :nodoc:
      # What `dependent: :purge_later` asks for: `azu/storage/joobq` gives it to a job.
      def purge_after_detaching : Nil
        purge
      end

      # :nodoc:
      # Deletes the row and the variants unless a record has the blob, and says whether it did.
      def forget : Bool
        forget { }
      end

      private def forget(& : ::CQL::Schema ->) : Bool
        forgotten = false
        Attachment.change do |schema|
          # A variant that is being made waits, and then finds no blob
          self.class.where(id: id!).lock.first if schema.dialect.supports_row_locks?
          unless Attachment.where(blob_id: id!).exists?
            VariantRecord.where(blob_id: id!).all.each(&.delete!)
            self.class.delete!(id!)
            yield schema
            forgotten = true
          end
        end
        forgotten
      rescue ::CQL::InvalidForeignKey
        # Attached meanwhile, by a transaction that has committed since.
        false
      end

      private def self.clean(filename : String) : String
        name = filename.scrub.gsub('\\', '/').rpartition('/').last.delete(&.control?).strip
        name = "file" if name.empty? || name.in?(".", "..")
        name.size > 255 ? name[0, 255] : name
      end

      # What was said about the file, else what its name says.
      private def self.type_of(content_type : String?, filename : String) : String
        media_type(content_type) || media_type(MIME.from_filename(filename, "")) || "application/octet-stream"
      end

      # Without its parameters, in small letters; nil for what is no type at all.
      private def self.media_type(value : String?) : String?
        type = value.to_s.partition(';').first.strip.downcase
        type if type.matches?(/\A[a-z0-9][a-z0-9!#$&^_.+-]{0,126}\/[a-z0-9][a-z0-9!#$&^_.+-]{0,126}\z/)
      end

      private def self.discard(service : Service, key : String) : Nil
        service.delete(key)
      rescue ex : Storage::Error
        Storage::Log.warn { "The #{service.name} service keeps a file that has no row: #{ex.class.name}" }
      end

      # Counts and digests what the service reads.
      private class Measured < IO
        getter size = 0_i64

        def initialize(@io : IO)
          @digest = Digest::MD5.new
        end

        def read(slice : Bytes) : Int32
          count = @io.read(slice)
          @digest.update(slice[0, count])
          @size += count
          count
        end

        def write(slice : Bytes) : NoReturn
          raise IO::Error.new("Not open for writing")
        end

        def checksum : String
          Base64.strict_encode(@digest.final)
        end
      end
    end
  end
end
