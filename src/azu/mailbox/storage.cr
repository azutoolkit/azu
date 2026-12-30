# Keeps raw inbound messages with `config.storage` instead of in the database: `require "azu/mailbox/storage"`. Those the
# database has from before are still read there.
require "./cql"
require "../storage/cql"

module Azu
  module Mailbox
    class InboundEmail
      include ::Azu::Storage::Attachments

      # :nodoc:
      has_one_attached :source_file
    end

    abstract class Sources
      # A file of `config.storage`, attached to the row.
      class Storage < Sources
        def keep(email : InboundEmail, raw : Bytes) : Nil
          # First, so that no transaction waits for the service
          blob = ::Azu::Storage::Blob.upload!(IO::Memory.new(raw, writable: false), "mail.eml", "message/rfc822")
          begin
            InboundEmail.schema.transaction do
              email.save!
              email.source_file.attach(blob)
            end
          rescue ex
            discard(blob)
            raise ex
          end
        end

        def read?(email : InboundEmail) : Bytes?
          email.source_file.blob?.try(&.read)
        end

        def forget(email : InboundEmail) : Nil
          email.source_file.purge
        end

        private def discard(blob : ::Azu::Storage::Blob) : Nil
          blob.purge
        rescue ex
          ::Azu::Storage::Log.warn { "The file of a mail that was not kept stays until the sweep: #{ex.class.name}" }
        end
      end

      known << Storage.new
      self.default = Storage.new
    end
  end
end
