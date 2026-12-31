# Keeps inbound mail in the database: `require "azu/mailbox/cql"`. The migration for its tables is in
# docs/reference/api/mailbox.md.
require "digest/sha256"
require "../cql/cql"
require "./mailbox"
require "./cql/sources"
require "./cql/inbound_email"
require "./cql/base"
require "./cql/router"
require "./cql/lifecycle"

module Azu
  module Mailbox
    # The raw message of a kept one is gone.
    class NotFound < Error
    end

    # Says which schema has the `azu_inbound_*` tables: `Azu::Mailbox.bind(AppDB)`, once, before the first mail.
    def self.bind(schema : ::CQL::Schema) : Nil
      InboundEmail.bind(schema)
      InboundEmailSource.bind(schema)
    end

    class Configuration
      # Where new raw messages go: the database, or `config.storage` with `require "azu/mailbox/storage"`.
      property sources : Sources { Sources.default }
    end
  end
end
