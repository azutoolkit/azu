require "../cql/cql"
require "./storage"
require "./cql/blob"
require "./cql/attachment"
require "./cql/attachments"
require "./cql/variant_record"
require "./cql/serving"
require "./cql/direct_upload"

module Azu
  module Storage
    # Says which schema has the `azu_storage_*` tables: `Azu::Storage.bind(AppDB)`, once, before the first file.
    def self.bind(schema : ::CQL::Schema) : Nil
      Blob.bind(schema)
      Attachment.bind(schema)
      VariantRecord.bind(schema)
      Instrumentation.storage_kept = -> { Blob.kept }
    end
  end
end
