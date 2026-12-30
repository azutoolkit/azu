require "../../spec_helper"
require "./database"

private alias Blob = Azu::Storage::Blob
private alias Attachment = Azu::Storage::Attachment

private def keep(content = "content", filename = "a.txt", **options) : Blob
  Blob.upload!(IO::Memory.new(content), filename, **options)
end

# Refuses to give a file back.
private class Stuck < Azu::Storage::Service::Memory
  def delete(key : String) : Nil
    raise Azu::Storage::ServiceError.new("down", retry: true)
  end
end

describe Azu::Storage::Blob do
  StorageDatabase.each("keeps a file with what is known about it") do |_, service|
    blob = Blob.find!(keep("content", "Año.png", metadata: JSON.parse(%({"width":3}))).id!)
    service.keys.should eq([blob.key])
    {blob.filename, blob.content_type, blob.byte_size, blob.service_name}.should eq({"Año.png", "image/png", 7, "memory"})
    blob.checksum.should eq(Azu::Storage.checksum("content"))
    blob.metadata["width"].as_i.should eq(3)
    blob.created_at.should be_close(Time.utc, 5.seconds)
    String.new(blob.read).should eq("content")
    part = IO::Memory.new
    blob.download(1_i64..3_i64) { |chunk| part.write(chunk) }
    part.to_s.should eq("ont")
  end

  StorageDatabase.each("does not take a name or a type as it was sent") do |_, _|
    {"C:\\Users\\ada\\a.txt" => "a.txt", "../../etc/passwd" => "passwd", ".." => "file", "" => "file", "a\r\nb.txt" => "ab.txt", "x" * 300 => "x" * 255}.each do |given, kept|
      keep(filename: given).filename.should eq(kept)
    end
    {"text/html; charset=utf-8" => "text/html", "IMAGE/PNG" => "image/png", "x" => "text/plain", "a/b\r\nX: y" => "text/plain", nil => "text/plain"}.each do |given, kept|
      keep(content_type: given).content_type.should eq(kept)
    end
    keep(filename: "unknown").content_type.should eq("application/octet-stream")
  end

  StorageDatabase.each("finds the service that has the file when the app uses another one now") do |_, service|
    blob = keep
    other = Azu::Storage::Service::Memory.new
    other.name = "archive"
    Azu::CONFIG.storage.service = other
    keep("new")
    String.new(blob.read).should eq("content")
    {service.keys.size, other.keys.size}.should eq({1, 1})
  end

  StorageDatabase.each("keeps no file without a row") do |schema, service|
    schema.transaction do
      keep
      service.keys.size.should eq(1)
      raise DB::Rollback.new
    end
    service.keys.should be_empty
    schema.exec("ALTER TABLE azu_storage_blobs RENAME TO azu_storage_gone")
    expect_raises(Exception) { keep }
    schema.exec("ALTER TABLE azu_storage_gone RENAME TO azu_storage_blobs")
    service.keys.should be_empty
  end

  StorageDatabase.each("deletes the file when the row is gone for good") do |schema, service|
    blob = keep
    schema.transaction do
      blob.purge.should be_true
      service.keys.size.should eq(1)
      raise DB::Rollback.new
    end
    service.keys.size.should eq(1)
    Blob.find?(blob.id!).should_not be_nil
    schema.transaction { blob.purge }
    service.keys.should be_empty
    Blob.find?(blob.id!).should be_nil
  end

  StorageDatabase.each("does not purge what a record has") do |_, service|
    blob = keep
    Attachment.new("avatar", "User", "7", blob.id!).save!
    blob.purge.should be_false
    service.keys.size.should eq(1)
    Blob.find?(blob.id!).should_not be_nil
  end

  it "sees a record that takes the file while it is purged" do
    PostgresSpec.require!
    StorageDatabase.open("postgres") do |schema, service|
      blob = keep
      taken, done = Channel(Nil).new, Channel(Exception?).new
      spawn do
        schema.transaction do
          Attachment.new("avatar", "User", "7", blob.id!).save!
          taken.send(nil)
          sleep 100.milliseconds # the purge waits for this transaction
        end
        done.send(nil)
      rescue ex
        done.send(ex)
      end
      taken.receive
      blob.purge.should be_false
      done.receive.should be_nil
      service.keys.size.should eq(1)
    end
  end

  it "lets the row go when the service cannot delete the file" do
    StorageDatabase.open("sqlite") do |_, _|
      Azu::CONFIG.storage.service = Stuck.new
      blob = keep
      blob.purge.should be_true
      Blob.find?(blob.id!).should be_nil
    end
  end
end

describe Azu::Storage::Attachment do
  StorageDatabase.each("finds the files of many records in two queries") do |schema, _|
    3.times { |index| Attachment.new("documents", "User", (index % 2).to_s, keep(filename: "#{index}.txt").id!).save! }
    Attachment.new("documents", "Post", "0", keep(filename: "post.txt").id!).save!
    Attachment.new("avatar", "User", "0", keep(filename: "avatar.txt").id!).save!

    statements = StorageDatabase.count(schema) do
      Attachment.of("User", ["0", "1", "9"], "documents").map { |file| {file.record_id, file.blob.filename} }
        .should eq([{"0", "0.txt"}, {"1", "1.txt"}, {"0", "2.txt"}])
    end
    statements.should eq(2)
    Attachment.of("User", ["0"]).map(&.name).should eq(%w[documents documents avatar])
    Attachment.of("User", [] of String).should be_empty
  end

  StorageDatabase.each("attaches a blob to a record once under one name") do |_, _|
    blob = keep
    Attachment.new("avatar", "User", "7", blob.id!).save!
    Attachment.new("cover", "User", "7", blob.id!).save!
    expect_raises(CQL::RecordNotUnique) { Attachment.new("avatar", "User", "7", blob.id!).save! }
  end
end
