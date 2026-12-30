require "../storage/database"
require "../../../src/azu/mailbox/cql"
require "../../../src/azu/mailbox/storage"

# The mailbox tables next to those of storage, on SQLite and on PostgreSQL, made by the migration of
# docs/reference/api/mailbox.md.
module MailboxDatabase
  class CreateAzuMailbox < CQL::Migration(20270102000000_i64)
    def change
      create_table :azu_inbound_emails do
        primary :id, Int64, auto_increment: true
        varchar :checksum, size: 64
        varchar :status, size: 16
        varchar :provider, size: 32
        varchar :recipient, size: 254, null: true
        varchar :mailbox, size: 255, null: true
        bigint :byte_size
        timestamp :created_at
        timestamp :updated_at
        index :checksum, unique: true
        index [:status, :created_at], name: "idx_azu_inbound_emails_status"
      end

      create_table :azu_inbound_email_sources do
        primary :id, Int64, auto_increment: true
        bigint :inbound_email_id
        blob :content
        foreign_key :inbound_email_id, references: :azu_inbound_emails
        index :inbound_email_id, unique: true
      end
    end
  end

  TABLES = %w[azu_inbound_email_sources azu_inbound_emails]

  # Each example runs on each database and with the raw mail in each place: the table, or `config.storage`.
  macro each(description, sources = %w[table storage], &example)
    {% for database in %w[sqlite postgres] %}
      {% for source in sources %}
        it "{{description.id}} ({{database.id}}, {{source.id}})" do
          {% if database == "postgres" %} PostgresSpec.require! {% end %}
          MailboxDatabase.open({{database}}, {{source}}) do |{{example.args.first}}, {{example.args[1]}}|
            {{example.body}}
          end
        end
      {% end %}
    {% end %}
  end

  def self.use(source : String) : Nil
    Azu::CONFIG.mailbox.sources = source == "table" ? Azu::Mailbox::Sources::Table.new : Azu::Mailbox::Sources::Storage.new
  end

  def self.open(database : String, source : String, &) : Nil
    before = Azu::CONFIG.mailbox
    StorageDatabase.open(database) do |schema, service|
      TABLES.each { |table| schema.exec("DROP TABLE IF EXISTS #{table}") }
      CreateAzuMailbox.new(schema).change
      Azu::Mailbox.bind(schema)
      Azu::CONFIG.mailbox = Azu::Mailbox::Configuration.new
      use(source)
      begin
        yield schema, service
      ensure
        TABLES.each { |table| schema.exec("DROP TABLE IF EXISTS #{table}") }
      end
    end
  ensure
    before.try { |original| Azu::CONFIG.mailbox = original }
  end
end
