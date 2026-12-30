module Azu
  module Storage
    # A variant that was made: which blob it is of, and how it was made. Its image is attached to it.
    class VariantRecord
      include ::CQL::ActiveRecord::Model(Int64)
      include Attachments
      db_context table: :azu_storage_variant_records

      property id : Int64?
      property blob_id : Int64
      property variation_digest : String

      has_one_attached :image

      def initialize(@blob_id : Int64, @variation_digest : String)
      end

      # :nodoc:
      def self.bind(schema : ::CQL::Schema) : Nil
        # Without `self` this is the macro of the same name
        self.db_context(schema: schema) # ameba:disable Style/RedundantSelf
      end
    end
  end
end
