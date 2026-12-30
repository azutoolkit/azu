require "../../spec_helper"
require "../../../src/azu/dev/dev"
require "../../../src/azu/storage/storage"
require "../storage/database"

private alias Store = Azu::Dev::StorageStore
private alias Service = Azu::Storage::Service

private def event(operation = "upload", bytes : Int64? = 2048_i64, error : String? = nil) : Azu::Instrumentation::StorageEvent
  Azu::Instrumentation::StorageEvent.new(operation, "archive", bytes, error, 12.milliseconds)
end

private def panel(storage : Store) : String
  html = Azu::Components::DevDashboardComponent.new(Azu::PerformanceMetrics.new, storage: storage).render
  start = html.index!("id='panel-storage'")
  html[start...(html.index("<section id='panel-", start + 1) || html.size)]
end

private def observed(&) : Array(Azu::Instrumentation::StorageEvent)
  events = [] of Azu::Instrumentation::StorageEvent
  Azu::Instrumentation.isolate do
    Azu::Instrumentation.on_storage { |event| events << event }
    yield
  end
  events
end

describe "Azu::Instrumentation.on_storage" do
  {"memory" => -> { Service::Memory.new.as(Service) }, "disk" => -> { Service::Disk.new(File.tempname("azu_observed")).as(Service) }}.each do |name, build|
    it "reports each operation with its bytes and never the key (#{name})" do
      service = build.call
      events = observed do
        service.upload("secret-key", IO::Memory.new("0123456789"))
        service.download("secret-key") { }
        service.download("secret-key", 2_i64..4_i64) { }
        service.delete("secret-key")
        expect_raises(Azu::Storage::NotFound) { service.download("secret-key") { } }
        expect_raises(Azu::Storage::IntegrityError) { service.upload("secret-key", IO::Memory.new("x"), checksum: "wrong") }
      end
      events.map { |event| {event.operation, event.bytes, event.error} }.should eq([
        {"upload", 10, nil}, {"download", 10, nil}, {"download", 3, nil}, {"delete", nil, nil},
        {"download", nil, "Azu::Storage::NotFound"}, {"upload", nil, "Azu::Storage::IntegrityError"},
      ])
      events.map(&.service).uniq!.should eq([name])
      events.to_s.should_not contain("secret-key")
    ensure
      service.as?(Service::Disk).try { |disk| FileUtils.rm_rf(disk.root) }
    end
  end

  it "does not count a reader who left as a failure" do
    service = Service::Memory.new
    service.upload("key", IO::Memory.new("content"))
    events = observed do
      expect_raises(HTTP::Server::ClientError) { service.download("key") { raise HTTP::Server::ClientError.new("gone") } }
    end
    events.map(&.error).should eq([nil])
  end
end

describe Azu::Dev::StorageStore do
  it "keeps the latest operations up to its capacity and counts the failed ones" do
    store = Store.new(2)
    store.record(event("upload"))
    store.record(event("download", nil, "Azu::Storage::NotFound"))
    store.record(event("delete", nil))
    store.operations.map(&.operation).should eq(%w[download delete])
    store.failed.should eq(1)
    store.clear
    store.operations.should be_empty
    expect_raises(ArgumentError) { Store.new(0) }
  end
end

describe "Dev dashboard Storage tab" do
  it "says when the app does not load azu/storage, and when nothing happened" do
    saved = Azu::Instrumentation.storage_services
    Azu::Instrumentation.storage_services = nil
    begin
      panel(Store.new).should contain("Storage is not loaded")
    ensure
      Azu::Instrumentation.storage_services = saved
    end
    panel(Store.new).should contain("No file was read or written")
  end

  it "lists the services and the operations, newest first and escaped" do
    store = Store.new
    store.record(event("upload"))
    store.record(event("download", nil, "<b>Error</b>"))
    html = panel(store)
    html.should contain("Service::Memory")
    html.should contain("lost at restart")
    html.index!("&lt;b&gt;Error&lt;/b&gt;").should be < html.index!(2048_i64.humanize_bytes)
    html.should contain("2 operations, 1 failed")
  end

  StorageDatabase.each("counts what the tables hold") do |_, _|
    2.times { |index| Azu::Storage::Blob.upload!(IO::Memory.new("12345"), "#{index}.txt") }
    store = Store.new
    store.kept.should eq(Azu::Instrumentation::StorageKept.new(2, 10, 2))
    Azu::Storage::Blob.upload!(IO::Memory.new("12345"), "3.txt")
    store.kept.try(&.files).should eq(2) # believed for a minute
    store.clear
    store.kept.try(&.files).should eq(3)
    panel(store).should contain("Attached to nothing")
  end

  it "shows which programs are missing, and nothing when none is needed" do
    saved = Azu::Instrumentation.storage_tools
    Azu::Instrumentation.storage_tools = nil
    panel(Store.new).should_not contain("Programs that read files")
    looked = 0
    Azu::Instrumentation.storage_tools = -> do
      looked += 1
      [Azu::Instrumentation::StorageTool.new("images", "vips", "libvips-tools"), Azu::Instrumentation::StorageTool.new("images of PDFs", nil, "poppler-utils")]
    end
    store = Store.new
    2.times { panel(store).should match(/vips.*images of PDFs.*not installed.*poppler-utils/m) }
    looked.should eq(1)
  ensure
    Azu::Instrumentation.storage_tools = saved
  end

  it "shows the page when the tables cannot be counted" do
    saved = Azu::Instrumentation.storage_kept
    Azu::Instrumentation.storage_kept = -> : Azu::Instrumentation::StorageKept { raise "no table" }
    begin
      panel(Store.new).should_not contain("Attached to nothing")
    ensure
      Azu::Instrumentation.storage_kept = saved
    end
  end
end

describe "Storage in azu dev's telemetry" do
  it "has the services and the operations, without names of files" do
    Store.instance.clear
    Store.instance.record(event("upload"))
    Store.instance.record(event("transform", 100_i64))
    Store.instance.record(event("transform", nil, "Azu::Storage::Transformer::Unprocessable"))
    Store.instance.record(event("download", nil, "Azu::Storage::NotFound"))
    saved = Azu::Instrumentation.storage_tools
    Azu::Instrumentation.storage_tools = -> { [Azu::Instrumentation::StorageTool.new("images", nil, "libvips-tools")] }
    data = JSON.parse(Azu::Dev::DashboardSnapshot.new(Azu::PerformanceMetrics.new, Time.utc, Azu::CONFIG.log).telemetry(Azu::CONFIG).to_json)
    data["features"]["storage"].should eq("enabled")
    storage = data["storage"]
    {storage["operations"], storage["failed"], storage["uploaded_bytes"]}.should eq({4, 2, 2048})
    storage["variants"].should eq(1)
    storage["tools"].should eq(JSON.parse(%([{"purpose":"images","program":null,"package":"libvips-tools"}])))
    storage["recent"][0]["operation"].should eq("download")
    storage["services"][0]["main"].should eq(true)
  ensure
    Azu::Instrumentation.storage_tools = saved
    Store.instance.clear
  end
end
