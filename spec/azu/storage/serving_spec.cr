require "../../spec_helper"
require "../../../src/azu/testing/testing"
require "./database"
require "./mock_store"

private alias Blob = Azu::Storage::Blob
private alias Service = Azu::Storage::Service

# An app with `Azu::Storage.app` at `/files`, which has the storage of *storage*.
private def with_files(storage = Azu::Storage::Configuration.new, handlers = Azu::Testing::Client.default_handlers, &)
  app = Azu::App.new
  storage.secret = "spec-secret"
  storage.serving = nil
  app.config.storage = storage
  app.routes { mount Azu::Storage.app(app.config), at: "/files" }
  Azu.with_config(app.config) { yield Azu::Testing::Client.new(app, handlers), app }
ensure
  storage.serving = nil
end

private def keep(content = "0123456789", filename = "a.txt", **options) : Blob
  Blob.upload!(IO::Memory.new(content), filename, **options)
end

# The service is there and does not answer.
private class Down < Azu::Storage::Service
  def upload(key : String, io : IO, checksum : String? = nil, content_type : String? = nil) : Nil
    io.skip_to_end
  end

  def download(key : String, range : Range(Int64, Int64)? = nil, &block : Bytes ->) : Nil
    raise Azu::Storage::ServiceError.new("The down service answered 503", retry: true)
  end

  def delete(key : String) : Nil
  end

  def exist?(key : String) : Bool
    true
  end
end

describe "Azu::Storage.app" do
  describe "the addresses of the disk and the memory" do
    {"disk"   => -> { Service::Disk.new(File.tempname("azu_serving")).as(Service) },
     "memory" => -> { Service::Memory.new.as(Service) }}.each do |name, build|
      it "gives a file to who has its address (#{name})" do
        with_files do |client|
          service = Azu::Storage.config.service = build.call
          service.upload("key", IO::Memory.new("content"))
          address = service.url("key", 5.minutes, "Año.txt", content_type: "text/plain")
          address.should start_with("/files/file?token=")

          response = client.get(address)
          {response.status_code, response.body}.should eq({200, "content"})
          response.headers["Content-Type"].should start_with("text/plain")
          response.headers["Content-Length"].should eq("7")
          response.headers["X-Content-Type-Options"].should eq("nosniff")
          response.headers["Content-Disposition"].should eq(%(inline; filename="A_o.txt"; filename*=UTF-8''A%C3%B1o.txt))
        ensure
          service.try(&.as?(Service::Disk)).try { |disk| FileUtils.rm_rf(disk.root) }
        end
      end
    end

    it "is not found once it expired, was changed, or its file is gone" do
      with_files do |client|
        with_fake_clock do |clock|
          service = Azu::Storage.service
          service.upload("key", IO::Memory.new("content"))
          address = service.url("key", 5.minutes, "a.txt")
          client.get(address).status_code.should eq(200)
          [address + "x", "/files/file", "/files/file?token=a.b", address.sub("/file?", "/other?")].each { |wrong| client.get(wrong).status_code.should eq(404) }
          clock.advance(5.minutes + 1.second)
          client.get(address).status_code.should eq(404)

          address = service.url("key", 5.minutes, "a.txt")
          service.delete("key")
          gone = client.get(address)
          gone.status_code.should eq(404)
          gone.headers["Content-Disposition"]?.should be_nil
        end
      end
    end

    it "makes no address before the app is mounted" do
      app = Azu::App.new
      app.config.storage.service = Service::Memory.new
      Azu.with_config(app.config) do
        expect_raises(Azu::Storage::ServiceError, "mount Azu::Storage.app") { Azu::Storage.service.url("key", 1.minute, "a.txt") }
        Azu::Storage.app
        expect_raises(Azu::Storage::ServiceError, "mount Azu::Storage.app") { Azu::Storage.service.url("key", 1.minute, "a.txt") }
      end
    end

    it "asks nobody to sign in, also in an app that asks everybody" do
      with_files do |_, app|
        request = HTTP::Request.new("GET", "/files/file?token=x")
        context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(IO::Memory.new))
        app.router.public_route?(context).should be_true
      end
    end
  end

  it "refuses to start in production without a secret, once the app is mounted" do
    storage = Azu::Storage::Configuration.new
    storage.service = Service::Disk.new("storage")
    storage.check_boot!(strict: true)
    app = Azu::App.new
    app.config.storage = storage
    app.config.env = Azu::Environment::Production
    Azu::Storage.app(app.config)
    Azu.with_config(app.config) do
      expect_raises(Azu::Env::MissingError, "STORAGE_SECRET") { storage.check_boot!(strict: true) }
    end
  end

  StorageDatabase.each("sends a browser on to the file") do |_, _|
    with_files(Azu::CONFIG.storage) do |client|
      blob = keep
      response = client.get(blob.redirect_path)
      response.status_code.should eq(302)
      response.headers["Cache-Control"].should eq("private, max-age=240")
      response.headers["Location"].should start_with("/files/file?token=")
      client.get(response.headers["Location"]).body.should eq("0123456789")
      blob.purge
      client.get(blob.redirect_path).status_code.should eq(404)
    end
  end

  StorageDatabase.each("gives the file itself, with ranges and validators") do |_, _|
    with_files(Azu::CONFIG.storage) do |client|
      blob = keep
      path = blob.proxy_path
      whole = client.get(path)
      {whole.status_code, whole.body, whole.headers["Cache-Control"], whole.headers["Accept-Ranges"]}.should eq({200, "0123456789", "private, max-age=3600", "bytes"})
      etag = whole.headers["ETag"]

      {"bytes=2-4" => {206, "234", "bytes 2-4/10"}, "bytes=7-" => {206, "789", "bytes 7-9/10"}, "bytes=-2" => {206, "89", "bytes 8-9/10"},
       "bytes=8-99" => {206, "89", "bytes 8-9/10"}, "bytes=10-" => {416, "", "bytes */10"}, "bytes=0-1,4-5" => {200, "0123456789", nil}}.each do |range, expected|
        part = client.get(path, headers: {"Range" => range})
        {part.status_code, part.body, part.headers["Content-Range"]?}.should eq(expected)
      end
      client.get(path, headers: {"Range" => "bytes=2-4", "If-Range" => etag}).status_code.should eq(206)
      client.get(path, headers: {"Range" => "bytes=2-4", "If-Range" => %("other")}).body.should eq("0123456789")

      unchanged = client.get(path, headers: {"If-None-Match" => %("other", W/#{etag})})
      {unchanged.status_code, unchanged.body}.should eq({304, ""})

      head = client.head(path)
      {head.status_code, head.headers["Content-Length"], head.body}.should eq({200, "10", ""})
    end
  end

  StorageDatabase.each("never shows a file that could run scripts") do |_, _|
    with_files(Azu::CONFIG.storage) do |client|
      {"a.html" => "text/html", "a.svg" => "image/svg+xml", "a.xml" => "application/xml", "a.bin" => nil}.each do |filename, type|
        blob = keep("<script>alert(1)</script>", filename, content_type: type)
        [blob.proxy_path("inline"), client.get(blob.redirect_path("inline")).headers["Location"]].each do |path|
          response = client.get(path)
          response.headers["Content-Disposition"].should start_with("attachment;")
          response.headers["X-Content-Type-Options"].should eq("nosniff")
        end
      end
      client.get(keep(filename: "a.png").proxy_path).headers["Content-Disposition"].should start_with("inline;")
      client.get(keep(filename: "a.png").proxy_path("attachment")).headers["Content-Disposition"].should start_with("attachment;")
    end
  end

  StorageDatabase.each("does not take one kind of address for another, and lets one expire") do |_, _|
    with_files(Azu::CONFIG.storage) do |client|
      with_fake_clock do |clock|
        blob = keep
        client.get(blob.redirect_path.sub("/blob?", "/proxy?")).status_code.should eq(404)
        lasting, passing = blob.proxy_path, blob.proxy_path(expires_in: 1.hour)
        clock.advance(2.hours)
        client.get(passing).status_code.should eq(404)
        client.get(lasting).status_code.should eq(200)
      end
    end
  end

  it "answers 502 while the service does not answer" do
    StorageDatabase.open("sqlite") do |_, _|
      Azu::CONFIG.storage.service = Down.new
      with_files(Azu::CONFIG.storage) do |client|
        response = client.get(keep.proxy_path)
        response.status_code.should eq(502)
        response.headers["ETag"]?.should be_nil
        response.headers["Cache-Control"]?.should_not eq("private, max-age=3600")
      end
    end
  end

  it "sends a browser to S3, and reads from there for the proxy" do
    StorageDatabase.open("sqlite") do |_, _|
      MockStore.s3 do |s3, _|
        Azu::CONFIG.storage.service = s3
        with_files(Azu::CONFIG.storage) do |client|
          blob = keep(filename: "a.html")
          location = client.get(blob.redirect_path).headers["Location"]
          location.should contain("X-Amz-Signature=")
          location.should contain("attachment")
          HTTP::Client.get(location).body.should eq("0123456789")
          client.get(blob.proxy_path, headers: {"Range" => "bytes=2-4"}).body.should eq("234")
        end
      end
    end
  end

  it "keeps the token of an address out of the access log" do
    with_files do |_|
      Azu::Storage.service.upload("key", IO::Memory.new("content"))
      Azu::LogText.target(Azu::Storage.service.url("key", 1.minute, "secret-name.txt")).should eq("/files/file?token=#{Azu::Env::REDACTED}")
    end
  end

  it "sends 100 MB through the app without having them in memory" do
    size = 100_i64 * 1024 * 1024
    root = File.tempname("azu_serving")
    with_files do |_, app|
      service = Azu::Storage.config.service = Service::Disk.new(root)
      Dir.mkdir_p(File.dirname(service.path_for("large")))
      File.open(service.path_for("large"), "w", &.truncate(size))
      server = app.server
      address = server.bind_unused_port
      spawn { server.listen }
      GC.collect
      before = GC.stats.heap_size
      received = 0_i64
      HTTP::Client.get("http://#{address}#{service.url("large", 1.minute, "large.bin")}") do |response|
        response.headers["Content-Length"].should eq(size.to_s)
        buffer = Bytes.new(64 * 1024)
        while (count = response.body_io.read(buffer)) > 0
          received += count
        end
      end
      received.should eq(size)
      (GC.stats.heap_size - before).should be < 32 * 1024 * 1024
      server.close
    end
  ensure
    root.try { |path| FileUtils.rm_rf(path) }
  end
end
