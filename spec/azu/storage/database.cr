require "sqlite3"
require "../../support/postgres"
require "../../../src/azu/storage/cql"

# The storage tables on SQLite and on PostgreSQL, made by the migration of docs/reference/api/storage-records.md.
module StorageDatabase
  class CreateAzuStorage < CQL::Migration(20270101000000_i64)
    def change
      create_table :azu_storage_blobs do
        primary :id, Int64, auto_increment: true
        varchar :key, size: 64
        varchar :filename, size: 255
        varchar :content_type, size: 255
        json :metadata
        varchar :service_name, size: 64
        bigint :byte_size
        varchar :checksum, size: 64
        timestamp :created_at
        index :key, unique: true
      end

      create_table :azu_storage_attachments do
        primary :id, Int64, auto_increment: true
        varchar :name, size: 64
        varchar :record_type, size: 255
        varchar :record_id, size: 64
        bigint :blob_id
        timestamp :created_at
        foreign_key :blob_id, references: :azu_storage_blobs
        index [:record_type, :record_id, :name, :blob_id], unique: true, name: "idx_azu_storage_attachments_uniqueness"
        index :blob_id
      end

      create_table :azu_storage_variant_records do
        primary :id, Int64, auto_increment: true
        bigint :blob_id
        varchar :variation_digest, size: 64
        foreign_key :blob_id, references: :azu_storage_blobs
        index [:blob_id, :variation_digest], unique: true, name: "idx_azu_storage_variant_records_uniqueness"
      end
    end
  end

  TABLES = %w[azu_storage_variant_records azu_storage_attachments azu_storage_blobs]

  # Every example runs on each database, with files in memory; those on PostgreSQL are pending without a server.
  macro each(description, &example)
    {% for database in %w[sqlite postgres] %}
      it "{{description.id}} ({{database.id}})" do
        {% if database == "postgres" %} PostgresSpec.require! {% end %}
        StorageDatabase.open({{database}}) do |{{example.args.first}}, {{example.args[1]}}|
          {{example.body}}
        end
      end
    {% end %}
  end

  # An app's own tables are declared by *declare*.
  class_getter declare = [] of CQL::Schema -> Nil

  def self.open(database : String, &) : Nil
    file = File.tempname("azu_storage", ".db")
    url = database == "sqlite" ? "sqlite3://#{file}?busy_timeout=5000&journal_mode=wal&foreign_keys=1" : PostgresSpec.url
    schema = Azu::CQL.schema(:storage_spec, url) { }
    declare.each(&.call(schema))
    drop(schema)
    schema.build
    CreateAzuStorage.new(schema).change
    before = Azu::CONFIG.storage.service
    service = Azu::Storage::Service::Memory.new
    Azu::CONFIG.storage.service = service
    Azu::Storage.bind(schema)
    yield schema, service
  ensure
    schema.try { |opened| drop(opened) }
    before.try { |original| Azu::CONFIG.storage.service = original }
    schema.try { |opened| Azu::CQL.close(opened) }
    ["", "-wal", "-shm"].each { |suffix| File.delete?("#{file}#{suffix}") } if file
  end

  # The statements the block sends.
  def self.count(schema : CQL::Schema, &) : Int32
    store = Azu::QueryStore.instance
    before = store.queries(limit: 10_000).size
    yield
    store.queries(limit: 10_000).size - before
  end

  private def self.drop(schema : CQL::Schema) : Nil
    (TABLES + schema.tables.keys.map(&.to_s)).uniq!.each { |table| schema.exec("DROP TABLE IF EXISTS #{table}") }
  end
end
