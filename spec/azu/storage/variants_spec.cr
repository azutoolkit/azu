require "../../spec_helper"
require "../../../src/azu/testing/testing"
require "../../../src/azu/storage/variants"
require "../../support/ci_pending"
require "./database"

private alias Blob = Azu::Storage::Blob
private alias Command = Azu::Storage::Command
private alias ImageType = Azu::Storage::ImageType
private alias Transformer = Azu::Storage::Transformer
private alias Variation = Azu::Storage::Variation
private alias VariantRecord = Azu::Storage::VariantRecord

module StorageVariantsSpec
  class Account
    include CQL::ActiveRecord::Model(Int64)
    include Azu::Storage::Attachments
    db_context table: :storage_variant_accounts

    property id : Int64?
    property name : String
    has_one_attached :avatar

    def initialize(@name : String)
    end

    def self.bind(schema)
      self.db_context(schema: schema)
    end
  end

  StorageDatabase::TABLES << "storage_variant_accounts"
  StorageDatabase.declare << ->(schema : CQL::Schema) do
    schema.table :storage_variant_accounts do
      primary :id, Int64
      text :name
    end
    Account.bind(schema)
    nil
  end

  # Says what it was asked, and makes "images" without a program.
  class Fake < Transformer
    getter made = Atomic(Int32).new(0)
    property dimensions = {100, 100}
    property before : -> = -> { }

    def size(source : String, type : ImageType) : {Int32, Int32}
      dimensions
    end

    def transform(source : String, type : ImageType, target : String, format : Variation::Format, variation : Variation) : Nil
      made.add(1)
      before.call
      File.write(target, "made")
    end
  end
end

private def fixture(name : String) : Bytes
  File.read("#{__DIR__}/../../fixtures/storage/#{name}").to_slice
end

private def keep(name : String, filename = name) : Blob
  Blob.upload!(IO::Memory.new(fixture(name)), filename)
end

# The size of an image and whether it is see-through, as libvips or ImageMagick says.
private def measure(image : Bytes) : {Int32, Int32}
  type = ImageType.of?(image) || raise "no image"
  file = File.tempname("azu-spec")
  File.write(file, image)
  Transformer.detect(Command.new).size(file, type)
ensure
  file.try { |path| File.delete?(path) }
end

private def with_transformer(transformer : Transformer, &)
  before = Azu::CONFIG.storage.@transformer
  Azu::CONFIG.storage.transformer = transformer
  yield
ensure
  Azu::CONFIG.storage.transformer = before || Transformer.detect(Azu::CONFIG.storage.command)
end

# A program of the spec's own.
private def with_script(body : String, &)
  directory = File.tempname("azu-command")
  Dir.mkdir(directory)
  program = File.join(directory, "tool")
  File.write(program, "#!/bin/sh\n#{body}\n", perm: 0o755)
  yield program, directory
ensure
  FileUtils.rm_rf(directory) if directory
end

private def with_app(&)
  app = Azu::App.new
  storage = Azu::CONFIG.storage
  secret, serving = storage.secret, storage.serving
  storage.secret = "spec-secret"
  storage.serving = nil
  app.config.storage = storage
  app.routes { mount Azu::Storage.app(app.config), at: "/files" }
  Azu.with_config(app.config) { yield Azu::Testing::Client.new(app) }
ensure
  if storage && secret
    storage.secret = secret
    storage.serving = serving
  end
end

private TOOLS = {
  "vips"   => ->(command : Command) { Transformer::Vips.new(command).as(Transformer) },
  "magick" => ->(command : Command) {
    six = Process.find_executable("magick").nil?
    (six ? Transformer::ImageMagick.new(command, "convert", ["identify"]) : Transformer::ImageMagick.new(command)).as(Transformer)
  },
}
private INSTALLED = {"vips" => !!Process.find_executable("vipsheader"), "magick" => !!(Process.find_executable("magick") || Process.find_executable("convert"))}

describe Azu::Storage::Variation do
  it "has a digest of its own for each way to make an image" do
    small = Variation.new(resize_to_limit: {200, 200})
    small.digest.should eq(Variation.from_json(small.to_json).digest)
    small.digest.size.should eq(64)
    others = [Variation.new(resize_to_fill: {200, 200}), Variation.new(resize_to_limit: {200, 201}),
              Variation.new(resize_to_limit: {200, 200}, format: :webp), Variation.new(resize_to_limit: {200, 200}, quality: 80)]
    ([small] + others).map(&.digest).uniq!.size.should eq(5)
  end

  it "refuses what makes no image" do
    expect_raises(ArgumentError, "needs a size") { Variation.new }
    expect_raises(ArgumentError, "not both") { Variation.new(resize_to_limit: {1, 1}, resize_to_fill: {1, 1}) }
    expect_raises(ArgumentError, "Width and height") { Variation.new(resize_to_limit: {0, 10}) }
    expect_raises(ArgumentError, "Width and height") { Variation.new(resize_to_fill: {10, 10_001}) }
    expect_raises(ArgumentError, "quality") { Variation.new(quality: 101) }
  end
end

describe Azu::Storage::ImageType do
  it "knows an image by its first bytes" do
    {"photo.jpg" => ImageType::Jpeg, "clear.png" => ImageType::Png, "moving.gif" => ImageType::Gif}.each do |name, type|
      ImageType.of?(fixture(name)[0, 12]).should eq(type)
    end
    ImageType.of?("RIFF1234WEBPVP8 ".to_slice).should eq(ImageType::Webp)
    ImageType.of?("\0\0\0\x18ftypavif".to_slice).should eq(ImageType::Avif)
    ImageType.of?("\0\0\0\x18ftypheic".to_slice).should eq(ImageType::Heic)
    ["", "RIFF", "RIFF1234WAVE", "<svg xmlns=\"http://www.w3.org/2000/svg\">", "%PDF-1.7 0000", "push graphic-context", "\0\0\0\x18ftypisom"].each do |other|
      ImageType.of?(other.to_slice).should be_nil
    end
  end
end

describe Azu::Storage::Command do
  it "runs a program without the environment of the app" do
    ENV["AZU_SPEC_SECRET"] = "hidden"
    with_script(%(echo "$1|$AZU_SPEC_SECRET|$HOME|$EXTRA")) do |program, directory|
      Command.new.run(program, ["a b; $(id)"], directory, {"EXTRA" => "given"}).should eq("a b; $(id)||#{directory}|given\n")
    end
  ensure
    ENV.delete("AZU_SPEC_SECRET")
  end

  it "says when a program failed or is not there" do
    with_script("echo secret-path >&2; exit 3") do |program, directory|
      error = expect_raises(Command::Failed, "tool could not process the file") { Command.new.run(program, [] of String, directory) }
      error.message.to_s.should_not contain("secret-path")
      expect_raises(Command::Missing, "nothing-here") { Command.new.run("nothing-here", [] of String, directory) }
    end
  end

  it "kills a program that hangs" do
    with_script("echo $$ > pid; exec sleep 60") do |program, directory|
      command = Command.new
      command.timeout = 300.milliseconds
      started = Time.instant
      expect_raises(Command::Failed, "took more than") { command.run(program, [] of String, directory) }
      (Time.instant - started).should be < 10.seconds
      Process.exists?(File.read(File.join(directory, "pid")).to_i64).should be_false
    end
  end

  it "keeps the beginning of what a program prints without holding it up" do
    with_script("head -c 3000000 /dev/zero | tr '\\0' x; head -c 3000000 /dev/zero >&2") do |program, directory|
      Command.new.run(program, [] of String, directory).bytesize.should eq(Command::MAX_OUTPUT)
    end
  end

  it "lets no more than its limit in at the same time, and gives a slot back after an error" do
    command = Command.new(1)
    command.patience = 50.milliseconds
    expect_raises(Exception, "inside") { command.slot { raise "inside" } }
    entered, leave = Channel(Nil).new, Channel(Nil).new
    spawn { command.slot { entered.send(nil); leave.receive } }
    entered.receive
    expect_raises(Command::Busy) { command.slot { } }
    leave.send(nil)
    command.slot { :free }.should eq(:free)
  end
end

describe Azu::Storage::Variant do
  TOOLS.each do |tool, build|
    describe "made by #{tool}" do
      it "fits an image into a size, upright and without its metadata" do
        CIPending.skip!("images", "#{tool} is not installed") unless INSTALLED[tool]
        String.new(fixture("photo.jpg")).scrub.should contain("SECRETPLACE")
        StorageDatabase.open("sqlite") do
          with_transformer(build.call(Command.new)) do
            photo = keep("photo.jpg", "me at home.jpg")
            made = photo.variant(resize_to_limit: {200, 200}, format: :webp).processed
            {made.filename, made.content_type}.should eq({"me at home.webp", "image/webp"})
            ImageType.of?(made.read).should eq(ImageType::Webp)
            # 400x300, and turned by its orientation
            measure(made.read).should eq({150, 200})

            {photo.variant(quality: 50), photo.variant(format: :png)}.each do |variant|
              content = variant.processed.read
              measure(content).should eq({300, 400})
              text = String.new(content).scrub
              text.should_not contain("SECRETPLACE")
              text.should_not match(/Exif|eXIf|GPS|exif/)
            end
          end
        end
      end

      it "never makes an image larger to fit, and cuts one to fill" do
        CIPending.skip!("images", "#{tool} is not installed") unless INSTALLED[tool]
        StorageDatabase.open("sqlite") do
          with_transformer(build.call(Command.new)) do
            measure(keep("clear.png").variant(resize_to_limit: {900, 900}).processed.read).should eq({300, 200})
            measure(keep("clear.png").variant(resize_to_fill: {100, 100}).processed.read).should eq({100, 100})
            measure(keep("clear.png").variant(resize_to_fill: {600, 500}).processed.read).should eq({600, 500})
          end
        end
      end

      it "takes the first frame of an animation" do
        CIPending.skip!("images", "#{tool} is not installed") unless INSTALLED[tool]
        StorageDatabase.open("sqlite") do
          with_transformer(build.call(Command.new)) do
            made = keep("moving.gif").variant(resize_to_limit: {30, 30}).processed
            {made.content_type, measure(made.read)}.should eq({"image/png", {30, 20}})
          end
        end
      end

      it "refuses an image with too many pixels, and one that is broken" do
        CIPending.skip!("images", "#{tool} is not installed") unless INSTALLED[tool]
        StorageDatabase.open("sqlite") do |_, service|
          with_transformer(build.call(Command.new)) do
            expect_raises(Transformer::Unprocessable, "too many pixels") { keep("huge.png").variant(format: :jpeg).processed }
            broken = Blob.upload!(IO::Memory.new("\x89PNG\r\n\x1A\nnothing"), "broken.png")
            expect_raises(Transformer::Unprocessable) { broken.variant(format: :jpeg).processed }
            {Blob.count, VariantRecord.count, service.keys.size}.should eq({2, 0, 2})
          end
        end
      end
    end
  end

  StorageDatabase.each "goes by the content of a file and not by its name" do |schema, service|
    with_transformer(StorageVariantsSpec::Fake.new) do
      ["<svg xmlns=\"http://www.w3.org/2000/svg\"/>", "push graphic-context", ""].each do |content|
        blob = Blob.upload!(IO::Memory.new(content), "photo.png", "image/png")
        expect_raises(Transformer::Unprocessable, "kind of file") { blob.variant(format: :png).processed }
      end
    end
  end

  StorageDatabase.each "is made once and kept" do |schema, service|
    fake = StorageVariantsSpec::Fake.new
    with_transformer(fake) do
      photo = keep("photo.jpg")
      variant = photo.variant(resize_to_limit: {10, 10})
      variant.processed?.should be_nil
      variant.processed.id.should eq(photo.variant(resize_to_limit: {10, 10}).processed.id)
      photo.variant(resize_to_limit: {11, 10}).processed.id.should_not eq(variant.processed.id)
      fake.made.get.should eq(2)
      # Attached to its record: no sweep takes it
      unattached = [] of Int64?
      Blob.each_unattached(older_than: -1.minute) { |blob| unattached << blob.id }
      unattached.should eq([photo.id])
    end
  end

  StorageDatabase.each "keeps one of two that are made at the same time" do |schema, service|
    fake = StorageVariantsSpec::Fake.new
    arrived, go = Channel(Nil).new, Channel(Nil).new
    fake.before = -> { arrived.send(nil); go.receive }
    with_transformer(fake) do
      photo = keep("photo.jpg")
      done = Channel(Int64 | Exception).new
      2.times do
        spawn do
          done.send(photo.variant(resize_to_limit: {10, 10}).processed.id!)
        rescue ex
          done.send(ex)
        end
      end
      2.times { arrived.receive }
      2.times { go.send(nil) }
      ids = [done.receive, done.receive]
      ids.uniq.size.should eq(1)
      {fake.made.get, VariantRecord.count, Blob.count, service.keys.size}.should eq({2, 1, 2, 2})
    end
  end

  StorageDatabase.each "goes with its image" do |schema, service|
    with_transformer(StorageVariantsSpec::Fake.new) do
      account = StorageVariantsSpec::Account.new("Ada")
      account.save!
      account.avatar.attach(IO::Memory.new(fixture("photo.jpg")), "photo.jpg")
      account.avatar.variant(resize_to_limit: {10, 10}).processed
      account.avatar.variant(format: :webp).processed
      {Blob.count, service.keys.size}.should eq({3, 3})
      account.avatar.blob.purge.should be_false
      VariantRecord.count.should eq(2)

      schema.transaction do |tx|
        account.avatar.purge
        tx.rollback
      end
      {Blob.count, VariantRecord.count, service.keys.size}.should eq({3, 2, 3})

      account.avatar.purge
      {Blob.count, VariantRecord.count, Azu::Storage::Attachment.count, service.keys.size}.should eq({0, 0, 0, 0})
    end
  end

  StorageDatabase.each "leaves nothing when its image is deleted meanwhile" do |schema, service|
    fake = StorageVariantsSpec::Fake.new
    with_transformer(fake) do
      photo = keep("photo.jpg")
      fake.before = -> { photo.purge; nil }
      expect_raises(Azu::Storage::NotFound) { photo.variant(format: :webp).processed }
      {Blob.count, VariantRecord.count, service.keys.size}.should eq({0, 0, 0})
    end
  end

  StorageDatabase.each "goes with its image when both happen at the same time" do |schema, service|
    photo = keep("photo.jpg")
    written, purged = Channel(Nil).new, Channel(Bool | Exception).new(1)
    spawn do
      written.receive
      purged.send(photo.purge)
    rescue ex
      purged.send(ex)
    end
    Azu::Storage::Attachment.change do
      VariantRecord.new(photo.id!, "digest").tap(&.save!).image.attach(IO::Memory.new("made"), "made.png")
      written.send(nil)
      sleep 200.milliseconds # the purge waits for this transaction
      purged.@queue.try(&.size).should eq(0)
    end
    purged.receive.should be_true
    {Blob.count, VariantRecord.count, service.keys.size}.should eq({0, 0, 0})
  end

  StorageDatabase.each "is made at its address, which nobody can change" do |schema, service|
    fake = StorageVariantsSpec::Fake.new
    with_transformer(fake) do
      with_app do |client|
        photo = keep("photo.jpg")
        variant = photo.variant(resize_to_limit: {10, 10}, format: :webp)
        redirect, proxy = variant.redirect_path, variant.proxy_path
        fake.made.get.should eq(0)

        response = client.get(redirect)
        response.status_code.should eq(302)
        client.get(response.headers["Location"]).body.should eq("made")
        response = client.get(proxy)
        {response.status_code, response.body, response.headers["Content-Type"]}.should eq({200, "made", "image/webp"})
        fake.made.get.should eq(1)

        client.get(redirect.sub("token=", "token=x")).status_code.should eq(404)
        # The address of the original is no address of a variant, and the other way round
        client.get(photo.redirect_path.sub("/blob", "/variant")).status_code.should eq(404)
        client.get(redirect.sub("/variant", "/blob")).status_code.should eq(404)
        photo.purge
        client.get(redirect).status_code.should eq(404)
      end
    end
  end

  it "answers 422 for a file that is no image and 503 when too many are being made" do
    StorageDatabase.open("sqlite") do
      with_transformer(StorageVariantsSpec::Fake.new) do
        with_app do |client|
          client.get(Blob.upload!(IO::Memory.new("text"), "a.png").variant(format: :png).redirect_path).status_code.should eq(422)

          command = Azu::CONFIG.storage.command
          Azu::CONFIG.storage.command = Command.new(1).tap(&.patience=(20.milliseconds))
          begin
            address = keep("photo.jpg").variant(format: :png).redirect_path
            Azu::CONFIG.storage.command.slot do
              response = client.get(address)
              {response.status_code, response.headers["Retry-After"]?}.should eq({503, "5"})
            end
            client.get(address).status_code.should eq(302)
          ensure
            Azu::CONFIG.storage.command = command
          end
        end
      end
    end
  end
end
