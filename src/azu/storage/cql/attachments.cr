module Azu
  module Storage
    # Gives a CQL model files. Include it after the model and name the files:
    #
    # ```
    # class User
    #   include CQL::ActiveRecord::Model(Int64)
    #   include Azu::Storage::Attachments
    #   db_context AppDB, :users
    #
    #   has_one_attached :avatar
    #   has_many_attached :documents
    # end
    #
    # user.avatar.attach(io, filename: "me.png")
    # ```
    #
    # A file that is replaced, purged or left by a deleted record goes when the transaction commits, and never before.
    # `dependent: false` keeps the blob, and `dependent: :purge_later` has a job delete it (`require "azu/storage/joobq"`).
    module Attachments
      abstract def azu_attachment_owner : Owner

      # :nodoc:
      # What an attachment knows about the record it belongs to.
      class Owner
        getter record_type : String
        @loaded = {} of String => Array(Attachment)

        def initialize(@record_type : String, @key : -> String?, @lock : -> Bool)
        end

        def record_id : String
          @key.call || raise Storage::Error.new("Save the #{record_type} before you attach a file to it")
        end

        def saved? : Bool
          !@key.call.nil?
        end

        # Makes other attachments to this record wait, and says whether it is still there.
        def lock : Bool
          @lock.call
        end

        def files(name : String) : Array(Attachment)
          return [] of Attachment unless saved?
          @loaded[name] ||= Attachment.of(record_type, [record_id], name)
        end

        def files=(loaded : Hash(String, Array(Attachment))) : Nil
          @loaded = loaded
        end

        def forget(name : String) : Nil
          @loaded.delete(name)
        end
      end

      macro included
        {% raise "Include Azu::Storage::Attachments after CQL::ActiveRecord::Model in #{@type}" unless @type.has_constant?(:AFTER_DESTROY) %}

        # :nodoc:
        AZU_ATTACHMENTS = {} of Nil => Nil

        @[DB::Field(ignore: true)]
        @[JSON::Field(ignore: true)]
        @[YAML::Field(ignore: true)]
        @azu_attachment_owner : ::Azu::Storage::Attachments::Owner?

        after_destroy :azu_release_attachments

        # :nodoc:
        def azu_attachment_owner : ::Azu::Storage::Attachments::Owner
          @azu_attachment_owner ||= begin
            record = self
            ::Azu::Storage::Attachments::Owner.new({{ @type.name.stringify }}, -> { record.id.try(&.to_s) }, -> { record.azu_lock_for_attachment })
          end
        end

        # :nodoc:
        def azu_lock_for_attachment : Bool
          rows = {{ @type }}.unscoped.where_primary_key(id!)
          rows = rows.lock if {{ @type }}.schema.dialect.supports_row_locks?
          !rows.first.nil?
        end

        # Reads the files of all *records* at once, so that a list of them does not ask for each.
        def self.preload_attachments(records : Array) : Nil
          owners = records.map(&.azu_attachment_owner).select(&.saved?)
          files = ::Azu::Storage::Attachment.of({{ @type.name.stringify }}, owners.map(&.record_id)).group_by(&.record_id)
          owners.each do |owner|
            loaded = files[owner.record_id]?.try(&.group_by(&.name)) || {} of String => Array(::Azu::Storage::Attachment)
            azu_attachment_names.each { |name| loaded[name] ||= [] of ::Azu::Storage::Attachment }
            owner.files = loaded
          end
        end

        # :nodoc:
        def self.azu_attachment_names : Array(String)
          \{% begin %}
            [\{% for name in AZU_ATTACHMENTS.keys %} \{{ name }}, \{% end %}] of String
          \{% end %}
        end

        private def azu_release_attachments : Nil
          \{% for name in AZU_ATTACHMENTS.keys %}
            \{{ name.id }}.release
          \{% end %}
        end
      end

      # One file: `user.avatar`. See `One`.
      macro has_one_attached(name, dependent = :purge)
        ::Azu::Storage::Attachments.declare({{ name }}, {{ dependent }}, One)
        {% AZU_ATTACHMENTS[name.id.stringify] = dependent %}
      end

      # Any number of files: `user.documents`. See `Many`.
      macro has_many_attached(name, dependent = :purge)
        ::Azu::Storage::Attachments.declare({{ name }}, {{ dependent }}, Many)
        {% AZU_ATTACHMENTS[name.id.stringify] = dependent %}
      end

      # :nodoc:
      macro declare(name, dependent, kind)
        {% raise "has_one_attached and has_many_attached take a name: has_one_attached :avatar" unless name.is_a?(SymbolLiteral) || name.is_a?(StringLiteral) %}
        {% unless {:purge, :purge_later, false}.includes?(dependent) %}
          {% raise "dependent: for #{name} is :purge, :purge_later or false, not #{dependent}" %}
        {% end %}
        {% if dependent == :purge_later && !::Azu::Storage.has_constant?(:PurgeJob) %}
          {% raise "dependent: :purge_later for #{name} needs a job: add `require \"azu/storage/joobq\"` before the model" %}
        {% end %}

        def {{ name.id }} : ::Azu::Storage::{{ kind }}
          ::Azu::Storage::{{ kind }}.new(azu_attachment_owner, {{ name.id.stringify }}, ::Azu::Storage::Dependent::{{ (dependent || :keep).id.camelcase }})
        end
      end
    end

    # :nodoc:
    # What becomes of the blob of a file that was detached.
    enum Dependent
      Keep
      Purge
      PurgeLater
    end

    # What `One` and `Many` share: the files of one record under one name.
    abstract class Attached
      # :nodoc:
      def initialize(@owner : Attachments::Owner, @name : String, @dependent : Dependent)
      end

      def attached? : Bool
        !files.empty?
      end

      # Keeps the content of *io* and attaches it. The record has to be saved.
      def attach(io : IO, filename : String, content_type : String? = nil, metadata : JSON::Any? = nil) : Attachment
        @owner.record_id
        blob = Blob.upload!(io, filename, content_type, metadata)
        begin
          attach(blob)
        rescue ex
          discard(blob)
          raise ex
        end
      end

      # Attaches a file of a form (`Azu::Params::Multipart::File`).
      def attach(upload : Params::Multipart::File) : Attachment
        upload.file.rewind
        attach(upload.file, upload.filename.presence || "file", upload.headers["Content-Type"]?)
      end

      # Attaches a file that is kept already. A blob can belong to several records.
      def attach(blob : Blob) : Attachment
        change do
          raise Storage::Error.new("The #{@owner.record_type} was deleted") unless @owner.lock
          # Read under the lock: what this record had when it was loaded may have changed since
          reload
          attachment = files.find { |file| file.blob_id == blob.id! } || add(blob)
          settle(attachment)
          attachment
        end
      end

      # Detaches the files and deletes them, unless another record has them too.
      def purge : Nil
        remove(files, Dependent::Purge)
      end

      # Detaches the files and keeps them, for `Blob`s that go on to another record.
      def detach : Nil
        remove(files, Dependent::Keep)
      end

      # Asks the database again the next time.
      def reload : self
        @owner.forget(@name)
        self
      end

      # :nodoc:
      # What happens to the files of a deleted record.
      def release : Nil
        reload
        remove(files, @dependent)
      end

      # What a new file does to the others.
      protected abstract def settle(attachment : Attachment) : Nil

      protected def files : Array(Attachment)
        @owner.files(@name)
      end

      protected def remove(attachments : Array(Attachment), dependent : Dependent) : Nil
        return if attachments.empty?
        change do
          attachments.each do |attachment|
            blob = attachment.blob
            Attachment.delete!(attachment.id!)
            case dependent
            in .keep?
            in .purge?       then blob.purge
            in .purge_later? then blob.purge_after_detaching
            end
          end
        end
      end

      private def add(blob : Blob) : Attachment
        Attachment.new(@name, @owner.record_type, @owner.record_id, blob.id!).tap do |attachment|
          attachment.blob = blob
          attachment.save!
        end
      end

      private def discard(blob : Blob) : Nil
        blob.purge
      rescue ex
        Log.warn { "A file that was not attached is kept: #{ex.class.name}" }
      end

      # What was read before is wrong afterwards, and wrong again after a rollback.
      private def change(& : -> T) : T forall T
        result = uninitialized T
        finished = false
        Attachment.change do |schema|
          schema.on_rollback { reload }
          result = yield
          finished = true
        end
        raise Storage::Error.new("The transaction was rolled back") unless finished
        result
      ensure
        reload
      end
    end

    # The file of a `has_one_attached`: `user.avatar`. A new one takes the place of the one before.
    class One < Attached
      def attachment? : Attachment?
        files.last?
      end

      def blob? : Blob?
        attachment?.try(&.blob)
      end

      # Raises `NotFound` when nothing is attached.
      def blob : Blob
        blob? || raise NotFound.new("The #{@owner.record_type} has no #{@name}")
      end

      delegate filename, content_type, byte_size, metadata, url, redirect_path, proxy_path, download, read, to: blob

      # Under the lock of `attach`, so of two at the same time the later one stays.
      protected def settle(attachment : Attachment) : Nil
        remove(files.reject { |file| file.id == attachment.id }, @dependent)
      end
    end

    # The files of a `has_many_attached`: `user.documents`, oldest first.
    class Many < Attached
      include Enumerable(Attachment)

      def each(& : Attachment ->) : Nil
        files.each { |file| yield file }
      end

      def size : Int32
        files.size
      end

      def empty? : Bool
        files.empty?
      end

      def blobs : Array(Blob)
        files.map(&.blob)
      end

      # Detaches one of them and deletes it, unless another record has it too. Answers false for an id of another record.
      def purge(attachment_id : Int64) : Bool
        found = files.select { |file| file.id == attachment_id }
        remove(found, Dependent::Purge)
        !found.empty?
      end

      protected def settle(attachment : Attachment) : Nil
      end
    end
  end
end
