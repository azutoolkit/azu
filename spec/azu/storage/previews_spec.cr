require "../../spec_helper"
require "../../../src/azu/storage/previews"
require "../../../src/azu/storage/analysis"
require "../../support/ci_pending"
require "./database"

private alias Blob = Azu::Storage::Blob
private alias Command = Azu::Storage::Command
private alias MediaType = Azu::Storage::MediaType
private alias Transformer = Azu::Storage::Transformer

private def fixture(name : String) : Bytes
  File.read("#{__DIR__}/../../fixtures/storage/#{name}").to_slice
end

private def keep(name : String) : Blob
  Blob.upload!(IO::Memory.new(fixture(name)), name)
end

private def keep(content : String, name : String) : Blob
  Blob.upload!(IO::Memory.new(content), name)
end

private def need(*programs : String) : Nil
  missing = programs.find { |program| Process.find_executable(program).nil? }
  CIPending.skip!("images", "#{missing} is not installed") if missing
end

private def size(blob : Blob) : {Int64, Int64}
  found = blob.analyze.metadata
  {found["width"].as_i64, found["height"].as_i64}
end

# Stands in for every program, and notes each call.
private class Recorder < Command
  getter calls = [] of {String, Array(String)}

  def initialize(@error : Command::Failed = Command::Failed.new("nothing here"))
    super()
  end

  def run(program : String, arguments : Array(String), directory : String, environment : Hash(String, String) = {} of String => String) : String
    calls << {program, arguments}
    raise @error
  end
end

private def with_command(command : Command, &)
  config = Azu::CONFIG.storage
  before = config.command
  config.command = command
  config.previewers = Azu::Storage::Previewer::DEFAULTS.map(&.call(command))
  yield
ensure
  if config && before
    config.command = before
    config.previewers = Azu::Storage::Previewer::DEFAULTS.map(&.call(before))
  end
end

describe Azu::Storage::MediaType do
  it "knows a file by its first bytes" do
    {"pages.pdf" => MediaType::Pdf, "sideways.mp4" => MediaType::Mp4, "short.webm" => MediaType::Matroska, "sound.mp3" => MediaType::Mp3}.each do |name, type|
      MediaType.of?(fixture(name)[0, 12]).should eq(type)
    end
    {"RIFF1234WAVE" => MediaType::Wav, "OggS00000000" => MediaType::Ogg, "fLaC00000000" => MediaType::Flac,
     "\xFF\xFB\x90\x00" => MediaType::Mp3, "\0\0\0\x14ftypqt  " => MediaType::Mp4}.each do |head, type|
      MediaType.of?(head.to_slice).should eq(type)
    end
    ["", "ID3", "#EXTM3U\n#EXT", "ffconcat ver", "RIFF1234AVI ", "\xFF\xD8\xFF\xE0", "\xFF\xF1\x50\x80", "<?xml versio"].each do |other|
      MediaType.of?(other.to_slice).should be_nil
    end
  end
end

describe "azu/storage/previews" do
  StorageDatabase.each "makes variants of a PDF, from its first page" do |schema, service|
    need("pdftoppm", "pdfinfo")
    pdf = keep("pages.pdf")
    made = pdf.variant(resize_to_limit: {100, 100}).processed
    {made.filename, made.content_type, size(made)}.should eq({"pages.png", "image/png", {100, 50}})
    pdf.variant(resize_to_limit: {100, 100}).processed.id.should eq(made.id)
    pdf.purge
    Blob.count.should eq(0)
  end

  it "makes an image of bounded size of a page of any size" do
    need("pdftoppm")
    StorageDatabase.open("sqlite") { size(keep("wall.pdf").variant(format: :jpeg).processed).should eq({2000, 2000}) }
  end

  it "makes variants of a video, upright, also of one shorter than a second" do
    need("ffmpeg", "ffprobe")
    StorageDatabase.open("sqlite") do
      made = keep("sideways.mp4").variant(resize_to_limit: {80, 80}, format: :webp).processed
      {made.content_type, size(made)}.should eq({"image/webp", {60, 80}})
      size(keep("short.webm").variant(format: :png).processed).should eq({160, 120})
    end
  end

  it "takes the first frame when the program has none at one second, but tries no second time after a timeout" do
    StorageDatabase.open("sqlite") do
      {Command::Failed => %w[1 0], Command::TimedOut => %w[1]}.each do |error, seconds|
        recorder = Recorder.new(error.new("nothing here"))
        with_command(recorder) do
          expect_raises(Transformer::Unprocessable) { keep("short.webm").variant(format: :png).processed }
          recorder.calls.map { |_, arguments| arguments[arguments.index!("-ss") + 1] }.should eq(seconds)
        end
      end
    end
  end

  it "refuses a PDF with a password, and files that are broken, too large, or have no picture" do
    need("pdftoppm", "ffmpeg")
    StorageDatabase.open("sqlite") do |_, service|
      blobs = [keep("locked.pdf"), keep("%PDF-1.4\nnothing", "broken.pdf"), keep("\0\0\0\x14ftypqt  nothing", "broken.mov"), keep("sound.mp3")]
      blobs.each { |blob| expect_raises(Transformer::Unprocessable) { blob.variant(format: :png).processed } }
      begin
        Azu::CONFIG.storage.max_preview_bytes = 10
        expect_raises(Transformer::Unprocessable, "too large") { keep("pages.pdf").variant(format: :png).processed }
      ensure
        Azu::CONFIG.storage.max_preview_bytes = 500_i64 * 1024 * 1024
      end
      service.keys.size.should eq(5)
    end
  end

  it "gives a playlist to no program, whatever its name" do
    StorageDatabase.open("sqlite") do
      recorder = Recorder.new
      with_command(recorder) do
        ["#EXTM3U\n#EXTINF:1,\nfile:///etc/passwd\n", "#EXTM3U\n#EXTINF:1,\nhttp://169.254.169.254/\n", "ffconcat version 1.0\nfile /etc/passwd\n"].each do |playlist|
          blob = Blob.upload!(IO::Memory.new(playlist), "film.mp4", "video/mp4")
          expect_raises(Transformer::Unprocessable) { blob.variant(format: :png).processed }
          blob.analyze.metadata.should eq(JSON.parse(%({"analyzed":true})))
        end
        recorder.calls.should be_empty
      end
    end
  end

  it "tells FFmpeg what the file is and lets it open nothing else" do
    StorageDatabase.open("sqlite") do
      recorder = Recorder.new
      with_command(recorder) do
        video = keep("sideways.mp4")
        expect_raises(Transformer::Unprocessable) { video.variant(format: :png).processed }
        video.analyze
        recorder.calls.map(&.first).should eq(%w[ffmpeg ffmpeg ffprobe])
        recorder.calls.each do |_, arguments|
          arguments.join(' ').should contain("-protocol_whitelist file -format_whitelist mov -f mov -i file:/")
        end
      end
    end
  end

  it "answers for a program that hangs" do
    directory = File.tempname("azu-hang")
    Dir.mkdir(directory)
    File.write(File.join(directory, "pdftoppm"), "#!/bin/sh\nexec sleep 60\n", perm: 0o755)
    path = ENV["PATH"]
    ENV["PATH"] = "#{directory}:#{path}"
    StorageDatabase.open("sqlite") do
      with_command(Command.new.tap(&.timeout=(200.milliseconds))) do
        expect_raises(Transformer::Unprocessable, "cannot be shown") { keep("pages.pdf").variant(format: :png).processed }
      end
    end
  ensure
    path.try { |before| ENV["PATH"] = before }
    directory.try { |made| FileUtils.rm_rf(made) }
  end
end

describe "Azu::Instrumentation.on_storage" do
  it "reports what the programs do, and why they could not, without a name or a key" do
    need("pdftoppm", "pdfinfo", "vips")
    events = [] of Azu::Instrumentation::StorageEvent
    pdf = nil
    StorageDatabase.open("sqlite") do
      pdf = keep("pages.pdf")
      broken = keep("%PDF-1.4\nnothing", "broken.pdf")
      image = nil
      Azu::Instrumentation.isolate do
        Azu::Instrumentation.on_storage { |event| events << event unless event.operation.in?("upload", "download") }
        image = pdf.variant(resize_to_limit: {50, 50}).processed
        pdf.variant(resize_to_limit: {50, 50}).processed # it is there
        pdf.analyze
        expect_raises(Transformer::Unprocessable) { broken.variant(format: :png).processed }
        broken.analyze
        broken.analyzed?.should be_true
      end
      events.map { |event| {event.operation, event.error} }.should eq([
        {"preview", nil}, {"transform", nil}, {"analyze", nil},
        {"preview", "Azu::Storage::Transformer::Unprocessable"}, {"analyze", "Azu::Storage::Command::Failed"},
      ])
      events[1].bytes.should eq(image.try(&.byte_size))
      events.map(&.service).uniq!.should eq([pdf.service_name])
      events.to_s.should_not contain("pages")
      events.to_s.should_not contain(pdf.key)
      Blob.kept.variants.should eq(1)
    end
  end

  it "knows the programs of the modules that are loaded" do
    tools = Azu::Instrumentation.storage_tools.try(&.call) || [] of Azu::Instrumentation::StorageTool
    tools.map(&.purpose).should eq(tools.map(&.purpose).uniq!)
    {"images", "images of PDFs", "images of videos", "pages of PDFs"}.each { |purpose| tools.map(&.purpose).should contain(purpose) }
    tools.find!(&.purpose.==("images of PDFs")).program.should eq(Process.find_executable("pdftoppm") && "pdftoppm")
  end
end

describe "azu/storage/analysis" do
  StorageDatabase.each "adds to the metadata what a file is, and no text of it" do |schema, service|
    need("vipsheader", "ffprobe", "pdfinfo")
    # 400x300, and turned by its orientation
    {"photo.jpg"    => %({"width":300,"height":400,"analyzed":true}),
     "sideways.mp4" => %({"width":120,"height":160,"duration":2.0,"analyzed":true}),
     "pages.pdf"    => %({"pages":2,"analyzed":true}),
     "locked.pdf"   => %({"analyzed":true})}.each do |name, metadata|
      blob = keep(name)
      blob.analyzed?.should be_false
      blob.analyze.metadata.should eq(JSON.parse(metadata))
      Blob.find!(blob.id!).metadata.should eq(JSON.parse(metadata))
      blob.analyzed?.should be_true
    end
    sound = keep("sound.mp3").analyze.metadata
    sound["duration"].as_f.should be_close(1.0, 0.2)
    sound["width"]?.should be_nil
  end

  it "sees the orientation of a photo with ImageMagick too" do
    program = Process.find_executable("magick") ? nil : "convert"
    need(program || "magick")
    six = Transformer::ImageMagick.new(Command.new, "convert", ["identify"])
    transformer = program ? six : Transformer::ImageMagick.new(Command.new)
    file = File.tempname("azu-photo")
    {"photo.jpg" => {300, 400}, "clear.png" => {300, 200}}.each do |name, size|
      File.write(file, fixture(name))
      transformer.shown_size(file, name.ends_with?("jpg") ? Azu::Storage::ImageType::Jpeg : Azu::Storage::ImageType::Png).should eq(size)
    end
  ensure
    file.try { |path| File.delete?(path) }
  end

  StorageDatabase.each "keeps what others wrote into the metadata meanwhile" do |schema, service|
    blob = keep("unknown", "a.bin")
    written, done = Channel(Nil).new, Channel(Exception?).new(1)
    spawn do
      written.receive
      blob.analyze
      done.send(nil)
    rescue ex
      done.send(ex)
    end
    Azu::Storage::Attachment.change do
      Blob.where(id: blob.id!).update_all(metadata: JSON.parse(%({"source":"import"})))
      written.send(nil)
      sleep 200.milliseconds # the analysis waits for this transaction
    end
    done.receive.should be_nil
    Blob.find!(blob.id!).metadata.should eq(JSON.parse(%({"source":"import","analyzed":true})))
  end

  it "says that the file was deleted" do
    StorageDatabase.open("sqlite") do
      blob = keep("unknown", "a.bin")
      Blob.delete!(blob.id!)
      expect_raises(Azu::Storage::NotFound) { blob.analyze }
    end
  end
end
