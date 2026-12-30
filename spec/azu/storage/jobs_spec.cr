require "../../spec_helper"
require "./database"
require "../../../src/azu/storage/joobq"

private alias Storage = Azu::Storage
private alias Blob = Azu::Storage::Blob

class StorageJobsNote
  include CQL::ActiveRecord::Model(Int64)
  include Azu::Storage::Attachments
  db_context table: :storage_jobs_notes

  property id : Int64?
  property title : String

  has_one_attached :scan, dependent: :purge_later
  has_many_attached :pages

  def initialize(@title : String)
  end

  def self.bind(schema : CQL::Schema) : Nil
    self.db_context(schema: schema)
  end
end

StorageDatabase.declare << ->(schema : CQL::Schema) do
  schema.table :storage_jobs_notes do
    primary :id, Int64, auto_increment: true
    text :title
  end
  StorageJobsNote.bind(schema)
  nil
end

# Deletes nothing while it is down.
private class Flaky < Azu::Storage::Service::Memory
  property? down = false

  def delete(key : String) : Nil
    raise Azu::Storage::ServiceError.new("busy", retry: true) if down?
    super
  end
end

private def queued(queue : String) : Array(String)
  store = JoobQ.store.as(JoobQ::RedisStore)
  store.redis.lrange(JoobQ::Keys.queue(queue), 0, -1).map(&.to_s)
end

# The queues as a worker finds them, empty before and after.
private def with_queues(&)
  JoobQ.set_config(JoobQ::Configure.new)
  config = Storage.config
  config.purge_queue = "azu_spec_purge"
  config.mirror_queue = "azu_spec_mirror"
  config.analyze_queue = "azu_spec_analyze"
  names = [config.purge_queue, config.mirror_queue, config.analyze_queue]
  names.each { |name| JoobQ.store.clear_queue(name) }
  yield
ensure
  names.try &.each { |name| JoobQ.store.clear_queue(name) }
end

private def work_off : Int32
  jobs = queued("azu_spec_purge")
  JoobQ.store.clear_queue("azu_spec_purge")
  jobs.each { |job| Storage::PurgeJob.from_json(job).perform }
  jobs.size
end

private def keep(name = "a.txt") : Blob
  Blob.upload!(IO::Memory.new("content"), name)
end

describe "azu/storage/joobq" do
  StorageDatabase.each("purges a blob in a job, and leaves one that was attached meanwhile") do |_, service|
    with_queues do
      first, second = keep, keep
      {first.purge_later, second.purge_later}.should eq({true, true})
      Blob.count.should eq(2)
      note = StorageJobsNote.create!(title: "note")
      note.pages.attach(second)

      work_off.should eq(2)
      Blob.all.map(&.id!).should eq([second.id!])
      service.keys.should eq([second.key])
    end
  end

  StorageDatabase.each("queues a purge with the commit, and not at all after a rollback") do |schema, _|
    with_queues do
      blob = keep
      schema.transaction do
        blob.purge_later
        queued("azu_spec_purge").should be_empty
      end
      queued("azu_spec_purge").size.should eq(1)

      expect_raises(Exception, "no") do
        schema.transaction do
          blob.purge_later
          raise "no"
        end
      end
      queued("azu_spec_purge").size.should eq(1)
    end
  end

  StorageDatabase.each("tries again to delete a file whose row is gone already") do |_, _|
    with_queues do
      service = Storage.config.service = Flaky.new
      blob = keep
      job = Storage::PurgeJob.from_json(Storage::PurgeJob.new(blob.id!, blob.key, blob.service_name).to_json)
      service.down = true
      expect_raises(Storage::ServiceError) { job.perform }
      Blob.count.should eq(0)
      service.keys.should eq([blob.key])

      service.down = false
      job.perform
      service.keys.should be_empty
      job.perform
    end
  end

  StorageDatabase.each("analyzes a file in a job, once, and tries again when the machine was busy") do |schema, service|
    with_queues do
      blob = Blob.upload!(IO::Memory.new("no known file"), "a.bin", metadata: JSON.parse(%({"source":"import"})))
      schema.transaction do
        blob.analyze_later.should be_true
        queued("azu_spec_analyze").should be_empty
      end
      job = Storage::AnalyzeJob.from_json(queued("azu_spec_analyze").first)

      command = Storage.config.command
      begin
        Storage.config.command = Storage::Command.new(1).tap(&.patience=(20.milliseconds))
        Storage.config.command.slot { expect_raises(Storage::Command::Busy) { job.perform } }
        Blob.find!(blob.id!).analyzed?.should be_false
        job.perform
      ensure
        Storage.config.command = command
      end
      Blob.find!(blob.id!).metadata.should eq(JSON.parse(%({"source":"import","analyzed":true})))

      service.delete(blob.key)
      job.perform # it does not read the file again
      blob.purge
      job.perform
    end
  end

  StorageDatabase.each("replaces and releases files with dependent: :purge_later") do |_, service|
    with_queues do
      note = StorageJobsNote.create!(title: "note")
      note.scan.attach(IO::Memory.new("1"), "1.txt")
      note.scan.attach(IO::Memory.new("2"), "2.txt")
      note.scan.filename.should eq("2.txt")
      service.keys.size.should eq(2)
      work_off.should eq(1)
      service.keys.should eq([note.scan.blob.key])

      note.pages.attach(IO::Memory.new("3"), "3.txt")
      note.pages.purge_later
      note.pages.should be_empty
      note.delete!
      Storage::Attachment.count.should eq(0)
      service.keys.size.should eq(2)
      work_off.should eq(2)
      service.keys.should be_empty
      Blob.count.should eq(0)
    end
  end

  StorageDatabase.each("sweeps blobs nothing has, and spares the young and the attached") do |_, _|
    with_queues do
      note = StorageJobsNote.create!(title: "note")
      note.pages.attach(IO::Memory.new("kept"), "kept.txt")
      5.times { |index| keep("old#{index}.txt") }
      Blob.where { id > 0_i64 }.update_all(created_at: Time.utc - 49.hours)
      keep("young.txt")

      found = [] of String
      Blob.each_unattached(batch: 2) { |blob| found << blob.filename }
      found.should eq(%w[old0.txt old1.txt old2.txt old3.txt old4.txt])

      Storage::SweepJob.new.perform
      work_off.should eq(5)
      Blob.order_by(id: :asc).all.map(&.filename).should eq(%w[kept.txt young.txt])
    end
  end

  StorageDatabase.each("says so when the job cannot be queued, and keeps the blob for the sweep") do |_, _|
    with_queues do
      blob = keep
      store = JoobQ.config.store
      JoobQ.config.store = JoobQ::RedisStore.new(host: "127.0.0.1", port: 1)
      begin
        blob.purge_later.should be_false
      ensure
        JoobQ.config.store = store
      end
      Blob.count.should eq(1)
    end
  end

  it "copies to the mirrors in a job" do
    with_queues do
      primary, copy = Storage::Service::Memory.new, Storage::Service::Memory.new
      mirror = Storage::Service::Mirror.new(primary, [copy]).sync_later
      before = Storage.config.service
      Storage.config.service = mirror
      begin
        mirror.upload("key", IO::Memory.new("content"), content_type: "text/plain")
        {primary.exist?("key"), copy.exist?("key")}.should eq({true, false})
        job = Storage::MirrorJob.from_json(queued("azu_spec_mirror").first)
        job.content_type.should eq("text/plain")
        job.perform
        copy.exist?("key").should be_true

        mirror.delete("key")
        queued("azu_spec_mirror").each { |waiting| Storage::MirrorJob.from_json(waiting).perform }
        copy.exist?("key").should be_false
      ensure
        Storage.config.service = before
      end
    end
  end

  it "can be registered with JoobQ as the documentation says" do
    JoobQ.set_config(JoobQ::Configure.new)
    JoobQ.configure do
      queue "azu_spec_purge", 1, Azu::Storage::PurgeJob
      queue "azu_spec_mirror", 1, Azu::Storage::MirrorJob
    end
    JoobQ.config.queues.keys.should contain("azu_spec_purge")
    JoobQ.config.queues.keys.should contain("azu_spec_mirror")
  ensure
    JoobQ.set_config(JoobQ::Configure.new)
  end
end
