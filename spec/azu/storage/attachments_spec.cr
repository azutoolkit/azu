require "../../spec_helper"
require "./database"

# Models with an Int64 and with a UUID key.
module StorageModels
  class User
    include CQL::ActiveRecord::Model(Int64)
    include Azu::Storage::Attachments
    db_context table: :storage_users

    property id : Int64?
    property name : String

    has_one_attached :avatar
    has_one_attached :contract, dependent: false
    has_many_attached :documents

    def initialize(@name : String)
    end

    def self.bind(schema : CQL::Schema) : Nil
      self.db_context(schema: schema)
    end
  end

  class Post
    include CQL::ActiveRecord::Model(UUID)
    include Azu::Storage::Attachments
    db_context table: :storage_posts

    property title : String

    has_one_attached :avatar

    def initialize(@title : String)
    end

    def self.bind(schema : CQL::Schema) : Nil
      self.db_context(schema: schema)
    end
  end
end

StorageDatabase.declare << ->(schema : CQL::Schema) do
  schema.table :storage_users do
    primary :id, Int64, auto_increment: true
    text :name
  end
  schema.table :storage_posts do
    primary :id, UUID
    text :title
  end
  StorageModels::User.bind(schema)
  StorageModels::Post.bind(schema)
  nil
end

private alias User = StorageModels::User
private alias Post = StorageModels::Post

private def user(name = "Ada") : User
  User.new(name).tap(&.save!)
end

private def text(content : String) : IO
  IO::Memory.new(content)
end

private def rows : {Int64, Int64}
  {Azu::Storage::Blob.count.to_i64, Azu::Storage::Attachment.count.to_i64}
end

describe Azu::Storage::Attachments do
  StorageDatabase.each("attaches one file, and a new one takes its place") do |_, service|
    ada = user
    ada.avatar.attached?.should be_false
    ada.avatar.blob?.should be_nil
    expect_raises(Azu::Storage::NotFound, "has no avatar") { ada.avatar.filename }

    ada.avatar.attach(text("first"), filename: "a.png")
    ada.avatar.attach(text("second"), filename: "b.png", content_type: "image/x-b")
    again = User.find!(ada.id!)
    [ada, again].each do |record|
      record.avatar.attached?.should be_true
      {record.avatar.filename, record.avatar.content_type, record.avatar.byte_size}.should eq({"b.png", "image/x-b", 6})
      String.new(record.avatar.read).should eq("second")
    end
    service.keys.size.should eq(1)
    rows.should eq({1, 1})
  end

  StorageDatabase.each("attaches many, and purges one or all of them") do |_, service|
    ada, bob = user, user("Bob")
    3.times { |index| ada.documents.attach(text(index.to_s), filename: "#{index}.txt") }
    bob.documents.attach(text("bob"), filename: "bob.txt")
    ada.documents.map(&.blob.filename).should eq(%w[0.txt 1.txt 2.txt])
    ada.documents.purge(bob.documents.first.id!).should be_false
    ada.documents.purge(ada.documents.first.id!).should be_true
    ada.documents.size.should eq(2)
    ada.documents.purge
    ada.documents.empty?.should be_true
    bob.documents.size.should eq(1)
    service.keys.size.should eq(1)
  end

  StorageDatabase.each("keeps a file that two records have until the last one lets go") do |_, service|
    ada, bob = user, user("Bob")
    blob = ada.avatar.attach(text("shared"), filename: "a.png").blob
    bob.avatar.attach(blob)
    2.times { bob.documents.attach(blob) }
    bob.documents.size.should eq(1)
    ada.avatar.purge
    bob.documents.purge
    service.keys.size.should eq(1)
    bob.avatar.purge
    service.keys.should be_empty
  end

  StorageDatabase.each("lets files go with their record, except those that are kept") do |_, service|
    ada = user
    ada.avatar.attach(text("avatar"), filename: "a.png")
    replaced = ada.contract.attach(text("draft"), filename: "c.pdf").blob
    kept = ada.contract.attach(text("contract"), filename: "c.pdf").blob
    ada.documents.attach(text("document"), filename: "d.txt")
    ada.delete!
    service.keys.sort.should eq([replaced.key, kept.key].sort)
    rows.should eq({2, 0})
  end

  StorageDatabase.each("changes nothing when the transaction rolls back") do |schema, service|
    ada = user
    ada.avatar.attach(text("first"), filename: "a.png")
    [-> { ada.avatar.attach(text("second"), filename: "b.png"); nil }, -> { ada.avatar.purge }, -> { ada.avatar.detach }, -> { ada.delete!; nil }].each do |change|
      schema.transaction do
        change.call
        raise DB::Rollback.new
      end
      ada.avatar.filename.should eq("a.png")
      String.new(ada.avatar.read).should eq("first")
      service.keys.size.should eq(1)
      rows.should eq({1, 1})
    end
  end

  StorageDatabase.each("detaches a file and keeps it") do |_, service|
    ada, bob = user, user("Bob")
    blob = ada.avatar.attach(text("a"), filename: "a.png").blob
    ada.avatar.detach
    ada.avatar.attached?.should be_false
    bob.avatar.attach(blob)
    service.keys.size.should eq(1)
  end

  StorageDatabase.each("takes nothing for a record that is not saved, or gone") do |_, service|
    expect_raises(Azu::Storage::Error, "Save the StorageModels::User before") { User.new("new").avatar.attach(text("a"), filename: "a.png") }
    User.new("new").avatar.attached?.should be_false
    ada = user
    User.delete!(ada.id!)
    expect_raises(Azu::Storage::Error, "was deleted") { ada.avatar.attach(text("a"), filename: "a.png") }
    service.keys.should be_empty
    rows.should eq({0, 0})
  end

  StorageDatabase.each("reads the files of a list at once") do |_, _|
    users = Array.new(4) { |index| user(index.to_s) }
    users[0..2].each { |record| record.avatar.attach(text("a"), filename: "#{record.name}.png") }
    users = User.order_by(id: :asc).all
    statements = StorageDatabase.count do
      User.preload_attachments(users)
      users.map(&.avatar.blob?.try(&.filename)).should eq(["0.png", "1.png", "2.png", nil])
      users.all?(&.documents.empty?).should be_true
    end
    statements.should eq(2)
  end

  StorageDatabase.each("tells records of two models with the same name apart, and takes a UUID") do |_, _|
    post = Post.new("title").tap(&.save!)
    post.avatar.attach(text("post"), filename: "post.png")
    user.avatar.attached?.should be_false
    Post.find!(post.id!).avatar.filename.should eq("post.png")
  end

  StorageDatabase.each("leaves one file when several take the place at the same time") do |_, service|
    ada = user
    5.times do
      done = Channel(Exception?).new
      8.times do |index|
        spawn do
          User.find!(ada.id!).avatar.attach(text(index.to_s), filename: "#{index}.png")
          done.send(nil)
        rescue ex
          done.send(ex)
        end
      end
      Array.new(8) { done.receive }.compact.should be_empty
      rows.should eq({1, 1})
      service.keys.size.should eq(1)
    end
  end

  StorageDatabase.each("attaches a blob again that another copy of the record let go") do |_, _|
    ada = user
    blob = ada.documents.attach(text("a"), filename: "a.txt").blob
    ada.documents.size.should eq(1)
    User.find!(ada.id!).documents.detach
    ada.documents.attach(blob)
    User.find!(ada.id!).documents.size.should eq(1)
  end

  it "waits for another writer on SQLite" do
    StorageDatabase.open("sqlite") do |schema, service|
      ada = user
      blob = Azu::Storage::Blob.upload!(text("a"), "a.txt")
      spare = Azu::Storage::Blob.upload!(text("b"), "b.txt")
      [-> { ada.avatar.attach(blob); nil }, -> { ada.avatar.purge }, -> { spare.purge.should be_true; nil }].each do |change|
        done = Channel(Exception?).new
        DB.open(schema.uri) do |other|
          other.using_connection do |writer|
            writer.exec("BEGIN IMMEDIATE")
            writer.exec("UPDATE storage_users SET name = 'changed'")
            spawn do
              change.call
              done.send(nil)
            rescue ex
              done.send(ex)
            end
            sleep 50.milliseconds
            writer.exec("COMMIT")
          end
        end
        done.receive.should be_nil
      end
      service.keys.should be_empty
    end
  end

  it "says why a file was not attached when its blob cannot be purged either" do
    StorageDatabase.open("sqlite") do |schema, _|
      ada = user
      schema.exec("CREATE TRIGGER no_attach BEFORE INSERT ON azu_storage_attachments BEGIN SELECT RAISE(ABORT, 'refused here'); END")
      schema.exec("CREATE TRIGGER no_purge BEFORE DELETE ON azu_storage_blobs BEGIN SELECT RAISE(ABORT, 'not purged'); END")
      expect_raises(Exception, "refused here") { ada.avatar.attach(text("a"), filename: "a.png") }
    end
  end

  StorageDatabase.each("attaches the file of a form") do |_, _|
    ada = user
    body = "--b\r\nContent-Disposition: form-data; name=\"avatar\"; filename=\"me.png\"\r\nContent-Type: image/png\r\n\r\ncontent\r\n--b--\r\n"
    request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=b"}, body)
    params = Azu::Params(Nil).new(request)
    ada.avatar.attach(params.files["avatar"])
    {ada.avatar.filename, ada.avatar.content_type, String.new(ada.avatar.read)}.should eq({"me.png", "image/png", "content"})
  end
end
