module Azu
  module Mailbox
    # The raw message of an `InboundEmail`, in a table of its own: a list of mails does not read them.
    class InboundEmailSource
      include ::CQL::ActiveRecord::Model(Int64)
      db_context table: :azu_inbound_email_sources

      property id : Int64?
      property inbound_email_id : Int64
      property content : Bytes

      def initialize(@inbound_email_id : Int64, @content : Bytes)
      end

      # :nodoc:
      def self.bind(schema : ::CQL::Schema) : Nil
        # Without `self` this is the macro of the same name
        self.db_context(schema: schema) # ameba:disable Style/RedundantSelf
      end
    end

    # Where raw messages are kept.
    abstract class Sources
      # What an app uses that does not say.
      class_property default : Sources { Table.new }

      # :nodoc:
      # Every place a message may be in: the app may have used another one before.
      class_getter known = [Table.new] of Sources

      # Writes the row of *email* and its raw message: both, or none.
      abstract def keep(email : InboundEmail, raw : Bytes) : Nil

      # The raw message, if it is here.
      abstract def read?(email : InboundEmail) : Bytes?

      # Deletes the raw message if it is here, with the transaction around this.
      abstract def forget(email : InboundEmail) : Nil

      # In the database, in `InboundEmailSource`.
      class Table < Sources
        def keep(email : InboundEmail, raw : Bytes) : Nil
          InboundEmail.schema.transaction do
            email.save!
            InboundEmailSource.new(email.id!, raw).save!
          end
        end

        def read?(email : InboundEmail) : Bytes?
          InboundEmailSource.find_by(inbound_email_id: email.id!).try(&.content)
        end

        def forget(email : InboundEmail) : Nil
          InboundEmailSource.where(inbound_email_id: email.id!).delete_all
        end
      end
    end
  end
end
