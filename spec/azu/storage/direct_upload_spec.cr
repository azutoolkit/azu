require "../../spec_helper"
require "../../../src/azu/testing/testing"
require "./database"
require "./mock_store"

private alias Blob = Azu::Storage::Blob
private alias Service = Azu::Storage::Service

module DirectUploadSpec
  struct UploadEndpoint
    include Azu::Endpoint(Azu::Storage::DirectUploadRequest, Azu::Storage::DirectUploadResponse)

    post "/direct_uploads"

    def call : Azu::Storage::DirectUploadResponse
      status 201
      Azu::Storage.direct_upload!(direct_upload_request, max_size: 20, content_types: ["image/*", "text/plain"])
    end
  end

  class Note
    include CQL::ActiveRecord::Model(Int64)
    include Azu::Storage::Attachments
    db_context table: :storage_notes

    property id : Int64?
    property title : String

    has_one_attached :cover

    def initialize(@title : String)
    end

    def self.bind(schema : CQL::Schema) : Nil
      self.db_context(schema: schema)
    end
  end
end

private alias Note = DirectUploadSpec::Note

StorageDatabase.declare << ->(schema : CQL::Schema) do
  schema.table :storage_notes do
    primary :id, Int64, auto_increment: true
    text :title
  end
  Note.bind(schema)
  nil
end

# An app that takes direct uploads, with the storage of the specs.
private def with_uploads(&)
  app = Azu::App.new
  storage = Azu::CONFIG.storage
  storage.secret = "spec-secret"
  storage.serving = nil
  app.config.storage = storage
  app.routes do
    endpoint DirectUploadSpec::UploadEndpoint
    mount Azu::Storage.app(app.config), at: "/files"
  end
  Azu.with_config(app.config) { yield Azu::Testing::Client.new(app) }
ensure
  Azu::CONFIG.storage.serving = nil
end

private def describe_file(content = "pixels", filename = "me.png", content_type = "image/png", **other)
  {filename: filename, content_type: content_type, byte_size: content.bytesize, checksum: Azu::Storage.checksum(content)}.merge(other)
end

private def ask(client, **file) : Azu::Storage::DirectUploadResponse
  response = client.post("/direct_uploads", json: describe_file(**file))
  response.status_code.should eq(201)
  Azu::Storage::DirectUploadResponse.from_json(response.body)
end

private def put(client, upload, content = "pixels", headers = {} of String => String)
  all = HTTP::Headers{"Content-Length" => content.bytesize.to_s}
  upload.headers.merge(headers).each { |name, value| all[name] = value }
  client.put(upload.url, headers: all, body: content)
end

private def note : Note
  Note.new("a").tap(&.save!)
end

describe "Azu::Storage.direct_upload!" do
  StorageDatabase.each("takes a file from the browser, and a form attaches it by its signed id") do |_, service|
    with_uploads do |client|
      upload = ask(client)
      upload.url.should start_with("/files/upload?token=")
      upload.headers.should eq({"Content-Type" => "image/png"})
      service.keys.should be_empty
      put(client, upload).status_code.should eq(204)

      record = note
      record.cover.attach(upload.signed_id)
      {record.cover.filename, record.cover.content_type, record.cover.byte_size, record.cover.read}.should eq({"me.png", "image/png", 6, "pixels".to_slice})
      client.get(client.get(record.cover.redirect_path).headers["Location"]).body.should eq("pixels")
    end
  end

  StorageDatabase.each("refuses what the endpoint does not take, and writes no row") do |_, _|
    with_uploads do |client|
      {describe_file("x" * 21), describe_file(content_type: "text/html"), describe_file(filename: "a.html", content_type: ""),
       describe_file.merge({byte_size: -1}), describe_file.merge({checksum: "x"}), describe_file(filename: "")}.each do |wrong|
        {wrong, client.post("/direct_uploads", json: wrong).status_code}.should eq({wrong, 422})
      end
      Blob.count.should eq(0)
      ask(client, filename: "../../notes.txt", content_type: "")
      blob = Blob.all.first
      {blob.filename, blob.content_type}.should eq({"notes.txt", "text/plain"})
    end
  end

  StorageDatabase.each("keeps only the file the address is for") do |_, service|
    with_uploads do |client|
      with_fake_clock do |clock|
        upload = ask(client)
        put(client, upload, "pixel5").status_code.should eq(400)
        put(client, upload, "pixels and more").status_code.should eq(400)
        put(client, upload, headers: {"Content-Type" => "text/html"}).status_code.should eq(400)
        put(client, Azu::Storage::DirectUploadResponse.new("", upload.url + "x", upload.headers)).status_code.should eq(404)
        client.get(upload.url).status_code.should eq(404)
        clock.advance(5.minutes + 1.second)
        put(client, upload).status_code.should eq(404)
        service.keys.should be_empty
      end
    end
  end

  StorageDatabase.each("stops reading a body without a length that is longer") do |_, service|
    with_uploads do |client|
      upload = ask(client)
      body = IO::Memory.new("pixels" + "x" * 1000)
      request = HTTP::Request.new("PUT", upload.url, HTTP::Headers{"Content-Type" => "image/png"}, body)
      response = HTTP::Server::Response.new(IO::Memory.new)
      context = HTTP::Server::Context.new(request, response)
      expect_raises(Azu::Response::BadRequest) { Azu::Storage::UploadServer.new.call(context) }.detail.should contain("checksum")
      body.pos.should eq(7)
      service.keys.should be_empty
    end
  end

  StorageDatabase.each("attaches no id that was not given out, that is old, or whose file never came") do |_, _|
    with_uploads do |client|
      with_fake_clock do |clock|
        upload = ask(client)
        record = note
        expect_raises(Azu::Storage::NotFound, "was not uploaded") { record.cover.attach(upload.signed_id) }
        put(client, upload)
        token = URI.parse(upload.url).query_params["token"]
        ["", "1", upload.signed_id + "x", token].each do |wrong|
          expect_raises(Azu::Storage::NotFound, "not the id") { record.cover.attach(wrong) }
        end
        clock.advance(1.day + 1.second)
        expect_raises(Azu::Storage::NotFound, "not the id") { record.cover.attach(upload.signed_id) }
        record.cover.attached?.should be_false

        blob = Blob.all.first
        signed_id = blob.signed_id
        blob.purge
        Blob.find_signed?(signed_id).should be_nil
      end
    end
  end

  StorageDatabase.each("gives the mirrors their copy when the file is attached") do |_, primary|
    with_uploads do |client|
      copy = Service::Memory.new
      mirror = Service::Mirror.new(primary, [copy])
      mirror.name = "mirrored"
      Azu::Storage.config.service = mirror
      Azu::Storage.config.add(primary)
      upload = ask(client)
      put(client, upload).status_code.should eq(204)
      copy.keys.should be_empty
      note.cover.attach(upload.signed_id)
      copy.keys.should eq(primary.keys)
    end
  end

  StorageDatabase.each("sends the browser to the bucket") do |_, _|
    with_uploads do |client|
      MockStore.s3 do |service, store|
        Azu::Storage.config.service = service
        upload = ask(client)
        URI.parse(upload.url).host.should_not be_nil
        headers = HTTP::Headers.new.tap { |all| upload.headers.each { |name, value| all[name] = value } }
        HTTP::Client.put(upload.url, headers, "pixels").status_code.should eq(200)
        record = note
        record.cover.attach(upload.signed_id)
        store.files[record.cover.blob.key].should eq({"image/png", "pixels".to_slice})
      end
    end
  end

  it "takes a file for the disk in chunks" do
    size = 200_i64 * 1024 * 1024
    disk = Service::Disk.new(File.tempname("azu_direct"))
    storage = Azu::Storage::Configuration.new
    storage.secret = "spec-secret"
    storage.service = disk
    app = Azu::App.new
    app.config.storage = storage
    app.routes { mount Azu::Storage.app(app.config), at: "/files" }
    Azu.with_config(app.config) do
      address = disk.url_for_direct_upload("long", 5.minutes, "video/mp4", size, Azu::Storage.checksum(Zeros.new(size)))
      headers = HTTP::Headers{"Content-Type" => "video/mp4", "Content-Length" => size.to_s}
      context = HTTP::Server::Context.new(HTTP::Request.new("PUT", address.url, headers, Zeros.new(size)), HTTP::Server::Response.new(IO::Memory.new))
      GC.collect
      before = GC.stats.heap_size
      Azu::Storage::UploadServer.new.call(context)
      disk.size("long").should eq(size)
      (GC.stats.heap_size - before).should be < 16 * 1024 * 1024
    end
  ensure
    disk.try { |kept| FileUtils.rm_rf(kept.root) }
  end
end

private class Zeros < IO
  def initialize(@left : Int64)
  end

  def read(slice : Bytes) : Int32
    count = Math.min(slice.size.to_i64, @left).to_i
    slice[0, count].fill(0)
    @left -= count
    count
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("read only")
  end
end
