require "../spec_helper"

module AccessLogSpec
  # Holds the fiber that passes lines on until the spec lets it go.
  class Gated < Log::Backend
    getter entered = ::Channel(Nil).new(16)
    getter gate = ::Channel(Nil).new
    getter messages = [] of String

    def initialize
      super(Log::DispatchMode::Direct)
    end

    def write(entry : Log::Entry) : Nil
      @entered.send(nil)
      @gate.receive?
      @messages << entry.message
    end
  end

  class Raising < Log::MemoryBackend
    def write(entry : Log::Entry) : Nil
      raise "the disk is full" if entry.message == "bad"
      super
    end
  end

  def self.entry(message : String) : Log::Entry
    Log::Entry.new("spec", Log::Severity::Info, message, Log::Metadata.empty, nil)
  end
end

describe Azu::AccessLog do
  it "passes lines on without being asked, in the order they came" do
    backend = Log::MemoryBackend.new
    lane = Azu::AccessLog.new.lane
    3.times { |i| lane.push(AccessLogSpec.entry("line #{i}"), backend) }
    wait_until { backend.entries.size == 3 }.should be_true
    backend.entries.map(&.message).should eq(["line 0", "line 1", "line 2"])

    # and again, after it had gone back to waiting
    lane.push(AccessLogSpec.entry("later"), backend)
    wait_until { backend.entries.size == 4 }.should be_true
  end

  it "gives each line to the backend it was meant for" do
    first, second = Log::MemoryBackend.new, Log::MemoryBackend.new
    log = Azu::AccessLog.new
    lane = log.lane
    lane.push(AccessLogSpec.entry("one"), first)
    lane.push(AccessLogSpec.entry("two"), second)
    log.flush
    first.entries.map(&.message).should eq(["one"])
    second.entries.map(&.message).should eq(["two"])
  end

  it "makes a request wait while its lane is full, and drops nothing" do
    backend = AccessLogSpec::Gated.new
    lane = Azu::AccessLog.new(lane_size: 2).lane
    written = [] of Int32
    spawn do
      8.times do |i|
        lane.push(AccessLogSpec.entry("line #{i}"), backend)
        written << i
      end
    end
    # the first batch is stuck in the backend, the lane has filled up behind it
    backend.entered.receive
    50.times { Fiber.yield }
    written.size.should be <= 4
    backend.messages.should be_empty

    backend.gate.close
    wait_until { backend.messages.size == 8 }.should be_true
    backend.messages.should eq(Array.new(8) { |i| "line #{i}" })
  end

  it "flushes the lines that were already on their way too" do
    backend = AccessLogSpec::Gated.new
    log = Azu::AccessLog.new
    lane = log.lane
    lane.push(AccessLogSpec.entry("on its way"), backend)
    backend.entered.receive
    lane.push(AccessLogSpec.entry("in the lane"), backend)
    flushed = false
    spawn { log.flush; flushed = true }
    50.times { Fiber.yield }
    flushed.should be_false

    backend.gate.close
    wait_until { flushed }.should be_true
    backend.messages.should eq(["on its way", "in the lane"])
  end

  it "passes on what it holds when it closes, and every line at once from then on" do
    backend = AccessLogSpec::Gated.new
    log = Azu::AccessLog.new(lane_size: 1)
    lane = log.lane
    lane.push(AccessLogSpec.entry("on its way"), backend)
    backend.entered.receive
    lane.push(AccessLogSpec.entry("in the lane"), backend)
    spawn { lane.push(AccessLogSpec.entry("waiting"), backend) } # the lane is full
    50.times { Fiber.yield }
    spawn { log.close }
    # the one that waited does not wait for the lane any more
    backend.entered.receive

    backend.gate.close
    wait_until { backend.messages.size == 3 }.should be_true
    backend.messages.to_set.should eq(Set{"on its way", "in the lane", "waiting"})
    lane.push(AccessLogSpec.entry("after"), backend)
    backend.messages.last.should eq("after")
  end

  it "writes a line that a backend refuses to standard error, and goes on" do
    backend = AccessLogSpec::Raising.new
    error = IO::Memory.new
    log = Azu::AccessLog.new(error: error)
    lane = log.lane
    ["good", "bad", "still good"].each { |message| lane.push(AccessLogSpec.entry(message), backend) }
    log.flush
    log.close
    ["bad", "good to the end"].each { |message| lane.push(AccessLogSpec.entry(message), backend) }
    backend.entries.map(&.message).should eq(["good", "still good", "good to the end"])
    error.to_s.scan(/^\S+ INFO spec: bad \(not logged: the disk is full\)$/m).size.should eq(2)
  end

  it "goes on when that cannot be written either" do
    backend = AccessLogSpec::Raising.new
    error = IO::Memory.new
    error.close
    lane = Azu::AccessLog.new(lane_size: 2, error: error).lane
    done = false
    # more than the lane holds: were the fiber gone, or its lines still there, the lane would stay full
    spawn do
      ["bad", "good 1", "bad", "good 2", "good 3", "good 4"].each { |message| lane.push(AccessLogSpec.entry(message), backend) }
      done = true
    end
    wait_until { done && backend.entries.size == 4 }.should be_true
    backend.entries.map(&.message).should eq(["good 1", "good 2", "good 3", "good 4"])
  end
end
