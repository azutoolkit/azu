module Azu
  module Storage
    # Which record has which file, under which name: `avatar` of the `User` with the id 7. The id is text, so records with
    # an `Int64`, a `UUID` or a ULID key can have files.
    class Attachment
      include ::CQL::ActiveRecord::Model(Int64)
      db_context table: :azu_storage_attachments

      property id : Int64?
      property name : String
      property record_type : String
      property record_id : String
      property blob_id : Int64
      property created_at : Time

      @[DB::Field(ignore: true)]
      @[JSON::Field(ignore: true)]
      @[YAML::Field(ignore: true)]
      @blob : Blob?

      def initialize(@name : String, @record_type : String, @record_id : String, @blob_id : Int64, @created_at : Time = Clock.now)
      end

      # :nodoc:
      def self.bind(schema : ::CQL::Schema) : Nil
        # Without `self` this is the macro of the same name
        self.db_context(schema: schema) # ameba:disable Style/RedundantSelf
      end

      # :nodoc:
      # A transaction whose first statement writes, for a database without row locks (SQLite): one that reads first and
      # finds that somebody else wrote since is refused there at once, where a writer waits for its turn.
      def self.change(& : ::CQL::Schema ->) : Nil
        schema = self.schema
        schema.transaction do
          schema.exec("UPDATE #{table} SET blob_id = blob_id WHERE 1 = 0") unless schema.dialect.supports_row_locks?
          yield schema
        end
      end

      # The files of these records with their blobs, oldest first, in two queries however many there are.
      def self.of(record_type : String, record_ids : Array(String), name : String? = nil) : Array(Attachment)
        return [] of Attachment if record_ids.empty?
        found = where(record_type: record_type, record_id: record_ids)
        found = found.where(name: name) if name
        attachments = found.order_by(id: :asc).all
        return attachments if attachments.empty?
        blobs = Blob.where(id: attachments.map(&.blob_id).uniq!).all.index_by(&.id!)
        attachments.each { |attachment| blobs[attachment.blob_id]?.try { |blob| attachment.blob = blob } }
        attachments
      end

      def blob : Blob
        @blob ||= Blob.find!(blob_id)
      end

      protected def blob=(blob : Blob) : Blob
        @blob = blob
      end
    end
  end
end
