require "../../spec_helper"
require "file_utils"
require "./mock_store"

private alias Service = Azu::Storage::Service

private def in_directory(& : String ->) : Nil
  dir = File.tempname("azu-storage")
  yield dir
ensure
  FileUtils.rm_rf(dir) if dir
end

private def each_service(name : String, & : Service ->) : Nil
  case name
  when "memory" then yield Service::Memory.new
  when "disk"   then in_directory { |dir| yield Service::Disk.new(dir) }
  when "s3"     then MockStore.s3 { |service, _| yield service }
  when "gcs"    then MockStore.gcs(TestKey.account) { |service, _| yield service }
  when "mirror" then yield Service::Mirror.new(Service::Memory.new, [Service::Memory.new])
  end
end

# Gives a byte pattern of *size* without having it, at most 1000 bytes at a time as a socket would.
private class Pattern < IO
  def initialize(@size : Int64)
    @at = 0_i64
  end

  def read(slice : Bytes) : Int32
    count = Math.min(Math.min(slice.size, 1000).to_i64, @size - @at).to_i
    count.times { |index| slice[index] = ((@at + index) % 251).to_u8 }
    @at += count
    count
  end

  def write(slice : Bytes) : Nil
    raise "not written to"
  end
end

%w[memory disk s3 gcs mirror].each do |name|
  describe "Azu::Storage::Service: #{name}" do
    it "keeps a file, replaces it, and deletes it" do
      each_service(name) do |service|
        service.name.should eq(name)
        service.exist?("docs/a.txt").should be_false
        service.upload("docs/a.txt", IO::Memory.new("first"))
        service.exist?("docs/a.txt").should be_true
        service.upload("docs/a.txt", IO::Memory.new("second"), Azu::Storage.checksum("second"), "text/plain")
        String.new(service.read("docs/a.txt")).should eq("second")
        2.times { service.delete("docs/a.txt") }
        service.exist?("docs/a.txt").should be_false
      end
    end

    it "keeps an empty file" do
      each_service(name) do |service|
        service.upload("empty", IO::Memory.new)
        service.exist?("empty").should be_true
        service.read("empty").should be_empty
      end
    end

    it "gives any bytes, whole and by range" do
      each_service(name) do |service|
        content = Pattern.new(200_000).getb_to_end
        service.upload("bytes", Pattern.new(200_000))
        service.read("bytes").should eq(content)
        {0_i64..0_i64, 5_i64..70_000_i64, 199_999_i64..199_999_i64}.each do |range|
          part = IO::Memory.new
          service.download("bytes", range) { |chunk| part.write(chunk) }
          part.to_slice.should eq(content[range])
        end
        expect_raises(ArgumentError, "both ends") { service.download("bytes", 0_i64...5_i64) { } }
        expect_raises(ArgumentError, "both ends") { service.download("bytes", 5_i64..4_i64) { } }
      end
    end

    it "keeps nothing, and the earlier file, when the checksum is another one" do
      each_service(name) do |service|
        service.upload("a", IO::Memory.new("good"))
        expect_raises(Azu::Storage::IntegrityError) { service.upload("a", IO::Memory.new("bad"), Azu::Storage.checksum("other")) }
        expect_raises(Azu::Storage::IntegrityError) { service.upload("b", IO::Memory.new("bad"), Azu::Storage.checksum("other")) }
        String.new(service.read("a")).should eq("good")
        service.exist?("b").should be_false
      end
    end

    it "says that a file is not there" do
      each_service(name) do |service|
        error = expect_raises(Azu::Storage::NotFound) { service.read("secret-key") }
        error.message.to_s.should_not contain("secret-key")
      end
    end

    it "takes no key that could leave its place" do
      each_service(name) do |service|
        ["", "/etc/passwd", "../x", "a/../x", "a..b", "a//b", "a/", ".hidden", "a\nb", "a b", "a?b", "a%2fb", "é", "a" * 201].each do |key|
          expect_raises(Azu::Storage::InvalidKey) { service.upload(key, IO::Memory.new("x")) }
          expect_raises(Azu::Storage::InvalidKey) { service.read(key) }
          expect_raises(Azu::Storage::InvalidKey) { service.delete(key) }
          expect_raises(Azu::Storage::InvalidKey) { service.exist?(key) }
        end
      end
    end

    it "passes on what the block raises" do
      each_service(name) do |service|
        service.upload("a", IO::Memory.new("content"))
        expect_raises(IO::Error, "the client left") { service.download("a") { raise IO::Error.new("the client left") } }
        expect_raises(ArgumentError, "mine") { service.download("a") { raise ArgumentError.new("mine") } }
      end
    end
  end
end

describe Azu::Storage::Service::Disk do
  it "spreads files over directories only the owner can read, and leaves no drafts" do
    in_directory do |dir|
      service = Service::Disk.new(dir)
      service.upload("ab12cd", IO::Memory.new("x"))
      path = File.join(dir, "ab/12/ab12cd")
      service.path_for("ab12cd").should eq(path)
      File.info(path).permissions.value.should eq(0o600)
      File.info(File.dirname(path)).permissions.value.should eq(0o700)
      expect_raises(Azu::Storage::IntegrityError) { service.upload("b", IO::Memory.new("x"), "no") }
      Dir.children(File.join(dir, "tmp")).should be_empty
    end
  end

  it "keeps keys apart that look alike" do
    in_directory do |dir|
      service = Service::Disk.new(dir)
      keys = %w[a a/b a_b a-b a.b a/b/c abcd ab/cd]
      keys.each { |key| service.upload(key, IO::Memory.new(key)) }
      keys.each { |key| String.new(service.read(key)).should eq(key) }
    end
  end

  it "gives a reader the file it opened when it is replaced meanwhile" do
    in_directory do |dir|
      service = Service::Disk.new(dir)
      service.upload("a", Pattern.new(200_000))
      size = 0
      service.download("a") do |chunk|
        service.upload("a", IO::Memory.new("new")) if size == 0
        size += chunk.size
      end
      size.should eq(200_000)
      String.new(service.read("a")).should eq("new")
    end
  end

  it "refuses a range past the end" do
    in_directory do |dir|
      service = Service::Disk.new(dir)
      service.upload("a", IO::Memory.new("abc"))
      expect_raises(ArgumentError, "not within") { service.download("a", 0_i64..3_i64) { } }
    end
  end
end

describe Azu::Storage::Service::ObjectStore do
  it "sends a long file in parts, and one that is exactly a part too" do
    part = MockStore::MIN_PART
    MockStore.s3 do |service, store|
      service.part_size = part
      {part * 2 + 10 => 3, part => 1, part - 1 => 0}.each do |size, parts|
        store.requests.clear
        content = Pattern.new(size).getb_to_end
        service.upload("long", Pattern.new(size), Azu::Storage.checksum(content))
        store.requests.count("PUT partNumber,uploadId").should eq(parts)
        store.files["long"][1].should eq(content)
      end
      store.uploads.should be_empty
    end
  end

  it "speaks the same protocol to Google" do
    MockStore.gcs(TestKey.account) do |service, store|
      service.part_size = MockStore::MIN_PART
      service.upload("long", Pattern.new(MockStore::MIN_PART + 1))
      store.files["long"][1].size.should eq(MockStore::MIN_PART + 1)
      store.requests.should eq(["POST uploads", "PUT partNumber,uploadId", "PUT partNumber,uploadId", "POST uploadId"])
    end
  end

  it "takes the parts back when the upload fails" do
    MockStore.s3 do |service, store|
      service.part_size = MockStore::MIN_PART
      expect_raises(Azu::Storage::IntegrityError) { service.upload("long", Pattern.new(MockStore::MIN_PART + 1), Azu::Storage.checksum("other")) }
      store.uploads.should be_empty
      store.files.should be_empty
      store.requests.last.should eq("DELETE uploadId")
    end
  end

  it "sees an error that comes with a good status when the parts are put together" do
    MockStore.s3 do |service, store|
      service.part_size = MockStore::MIN_PART
      store.fail_completion = true
      error = expect_raises(Azu::Storage::ServiceError, "did not complete the upload, InternalError") { service.upload("long", Pattern.new(MockStore::MIN_PART + 1)) }
      error.retry?.should be_true
      store.files.has_key?("long").should be_false
    end
  end

  it "asks again when the provider is busy, three times at most" do
    MockStore.s3 do |service, store|
      store.failures << {503, "<Error><Code>SlowDown</Code></Error>"} << {500, ""}
      service.upload("a", IO::Memory.new("content"))
      store.requests.should eq(["PUT", "PUT", "PUT"])
      3.times { store.failures << {503, "<Error><Code>SlowDown</Code><Message>secret detail</Message></Error>"} }
      error = expect_raises(Azu::Storage::ServiceError, "The s3 service is busy, or had an error of its own (503, SlowDown)") { service.read("a") }
      error.retry?.should be_true
      store.requests.size.should eq(6)
    end
  end

  it "does not ask again when it is refused, and says why without the provider's words" do
    MockStore.s3 do |_, store|
      other = Service::S3.new("files", "auto", Azu::Cloud::Credentials.new("AKID", "wrong"), store.origin)
      error = expect_raises(Azu::Storage::ServiceError, "did not accept the key, or the key may not do this (403, SignatureDoesNotMatch)") { other.upload("a", IO::Memory.new("x")) }
      error.retry?.should be_false
      store.requests.size.should eq(1)
      store.failures << {404, "<Error><Code>NoSuchBucket</Code></Error>"}
      expect_raises(Azu::Storage::ServiceError, "refused (404, NoSuchBucket)") { other.read("a") }
    end
  end

  it "does not take a connection that broke off for the end of the file" do
    MockStore.s3 do |service, store|
      service.upload("a", IO::Memory.new("content"))
      store.cut = true
      got = IO::Memory.new
      error = expect_raises(Azu::Storage::ServiceError) { service.download("a") { |chunk| got.write(chunk) } }
      error.retry?.should be_true
      # Not asked again: the block has had a part.
      got.to_s.should eq("content")
      store.requests.count("GET").should eq(1)
    end
  end

  it "makes an address that names the file" do
    MockStore.s3 do |service, _|
      service.upload("a", IO::Memory.new("content"), nil, "text/plain")
      url = service.url("a", 5.minutes, %(Año "1".txt), "attachment", "text/csv")
      response = HTTP::Client.get(url)
      response.body.should eq("content")
      response.headers["Content-Type"].should start_with("text/csv")
      response.headers["Content-Disposition"].should eq(%(attachment; filename="A_o _1_.txt"; filename*=UTF-8''A%C3%B1o%20%221%22.txt))
      URI.parse(url).query_params["X-Amz-Expires"].should eq("300")
    end
  end

  it "binds a direct upload to its type, length and checksum" do
    MockStore.s3 do |service, store|
      upload = service.url_for_direct_upload("a", 5.minutes, "image/png", 7_i64, Azu::Storage.checksum("content"))
      URI.parse(upload.url).query_params["X-Amz-SignedHeaders"].should eq("content-length;content-md5;content-type;host")
      upload.headers.should eq({"Content-Type" => "image/png", "Content-MD5" => Azu::Storage.checksum("content")})
      headers = HTTP::Headers.new.tap { |all| upload.headers.each { |name, value| all[name] = value } }
      HTTP::Client.put(upload.url, headers, "content").status_code.should eq(200)
      store.files["a"].should eq({"image/png", "content".to_slice})
      HTTP::Client.put(upload.url, headers, "another").status_code.should eq(403)
    end
    MockStore.gcs(TestKey.account) do |service, _|
      upload = service.url_for_direct_upload("a", 5.minutes, "image/png", 7_i64, "x==")
      upload.headers["X-Goog-Content-Length-Range"].should eq("7,7")
      URI.parse(upload.url).query_params["X-Goog-SignedHeaders"].should eq("content-md5;content-type;host;x-goog-content-length-range")
    end
  end

  it "uploads and downloads 200 MB without having them in memory" do
    MockStore.s3 do |service, store|
      store.discard = true
      in_directory do |dir|
        disk = Service::Disk.new(dir)
        size = 200_i64 * 1024 * 1024
        GC.collect
        before = GC.stats.heap_size
        service.upload("long", Pattern.new(size))
        disk.upload("long", Pattern.new(size))
        store.huge = size
        {service, disk}.each do |from|
          read = 0_i64
          from.download("long") { |chunk| read += chunk.size }
          read.should eq(size)
        end
        store.received.should be >= size
        (GC.stats.heap_size - before).should be < 64 * 1024 * 1024
      end
    end
  end
end

describe Azu::Storage::Service::S3 do
  it "finds the bucket's address" do
    Service::S3.base("photos", "eu-west-1", nil).to_s.should eq("https://photos.s3.eu-west-1.amazonaws.com")
    Service::S3.base("my.photos", "eu-west-1", nil).to_s.should eq("https://s3.eu-west-1.amazonaws.com/my.photos")
    Service::S3.base("photos", "auto", "https://account.r2.cloudflarestorage.com/").to_s.should eq("https://account.r2.cloudflarestorage.com/photos")
  end

  it "refuses settings that cannot be right" do
    key = Azu::Cloud::Credentials.new("a", "b")
    expect_raises(ArgumentError, "bucket") { Service::S3.new("a/b", "auto", key) }
    expect_raises(ArgumentError, "region") { Service::S3.new("photos", "evil.example/", key) }
    ["ftp://host", "https://user:pw@host", "https://host?x=1"].each do |endpoint|
      expect_raises(ArgumentError, "endpoint") { Service::S3.new("photos", "auto", key, endpoint) }
    end
    expect_raises(ArgumentError, "5 MiB") { Service::S3.new("photos", "auto", key).part_size = 1024 }
    Service::S3.new("photos", "auto", key).inspect.should eq("#<Azu::Storage::Service::S3 s3>")
  end
end

private class Refusing < Service
  property? refuses = true
  getter inner = Service::Memory.new

  def upload(key : String, io : IO, checksum : String? = nil, content_type : String? = nil) : Nil
    raise Azu::Storage::ServiceError.new("down", retry: true) if refuses?
    @inner.upload(key, io, checksum, content_type)
  end

  def download(key : String, range : Range(Int64, Int64)? = nil, &block : Bytes ->) : Nil
    @inner.download(key, range, &block)
  end

  def delete(key : String) : Nil
    raise Azu::Storage::ServiceError.new("down", retry: true) if refuses?
    @inner.delete(key)
  end

  def exist?(key : String) : Bool
    @inner.exist?(key)
  end
end

describe Azu::Storage::Service::Mirror do
  it "copies to every mirror, one that fails included later" do
    down, other = Refusing.new, Service::Memory.new
    mirror = Service::Mirror.new(Service::Memory.new, [down, other] of Service)
    mirror.upload("a", IO::Memory.new("content"))
    String.new(other.read("a")).should eq("content")
    down.exist?("a").should be_false
    expect_raises(Azu::Storage::ServiceError, "down") { mirror.sync("a") }

    down.refuses = false
    mirror.sync("a")
    String.new(down.read("a")).should eq("content")

    mirror.delete("a")
    {down, other}.each { |service| service.exist?("a").should be_false }
  end

  it "leaves the copies to a job" do
    copy = Service::Memory.new
    mirror = Service::Mirror.new(Service::Memory.new, [copy])
    jobs = [] of {String, String?}
    mirror.later = ->(key : String, type : String?) { jobs << {key, type}; nil }
    mirror.upload("a", IO::Memory.new("content"), nil, "text/plain")
    copy.exist?("a").should be_false
    jobs.should eq([{"a", "text/plain"}])
    # A copy that comes after the deletion has nothing to copy.
    mirror.sync("a")
    copy.exist?("a").should be_true
    mirror.primary.delete("a")
    mirror.sync("a")
    copy.exist?("a").should be_false
  end
end
