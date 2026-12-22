require "../spec_helper"

class OutboxSpecChannel < Azu::Channel
  def on_connect
  end

  def on_message(message : String)
  end

  def on_binary(binary : Bytes)
  end

  def on_ping(message : String)
  end

  def on_pong(message : String)
  end

  def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
  end
end

# The peer of a connection: keeps what the server wrote, and can stop taking it, as a peer whose window is full.
private class OutboxSpecPeer < IO
  getter written = IO::Memory.new
  property? stalled = false
  property? broken = false
  property failure : Exception? = nil
  getter? closed = false
  # A write has begun, and waits for the peer to take it.
  getter? holding_write = false

  def initialize
    @lock = Mutex.new
  end

  def read(slice : Bytes) : Int32
    until closed?
      sleep 1.millisecond
    end
    0
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("Broken pipe") if broken?
    failure.try { |error| raise error }
    while stalled? && !closed?
      @holding_write = true
      sleep 1.millisecond
    end
    @holding_write = false
    raise IO::Error.new("Closed stream") if closed?
    @lock.synchronize { @written.write(slice) }
  end

  def close : Nil
    @closed = true
  end

  # The frames written so far: opcode and payload. A server never masks.
  def frames : Array({UInt8, Bytes})
    bytes = @lock.synchronize { @written.to_slice.dup }
    frames = [] of {UInt8, Bytes}
    at = 0
    while at + 2 <= bytes.size
      size = (bytes[at + 1] & 0x7f).to_i
      head = 2
      if size == 126
        break if at + 4 > bytes.size # the writer, on another thread, is in the middle of this frame
        size = (bytes[at + 2].to_i << 8) | bytes[at + 3].to_i
        head = 4
      end
      break if at + head + size > bytes.size
      frames << {bytes[at] & 0x0f_u8, bytes[at + head, size]}
      at += head + size
    end
    frames
  end

  def texts : Array(String)
    frames.select { |opcode, _| opcode == 1 }.map { |_, payload| String.new(payload) }
  end

  def close_code : Int32?
    frames.find { |opcode, _| opcode == 8 }.try { |_, payload| (payload[0].to_i << 8) | payload[1].to_i }
  end
end

private def connect(peer : OutboxSpecPeer) : OutboxSpecChannel
  protocol = Azu::Channel::BoundedProtocol.new(peer, 1024 * 1024)
  OutboxSpecChannel.new(HTTP::WebSocket.new(protocol)).tap(&.transport=(peer))
end

private def with_outbox_capacity(capacity : Int32, &)
  previous = Azu::CONFIG.websocket.outbox_capacity
  Azu::CONFIG.websocket.outbox_capacity = capacity
  yield
ensure
  Azu::CONFIG.websocket.outbox_capacity = previous if previous
end

describe Azu::Channel::Outbox do
  it "delivers a broadcast to the peers that read while one of them does not" do
    stalled = OutboxSpecPeer.new.tap(&.stalled=(true))
    healthy = OutboxSpecPeer.new
    topic = "outbox:#{Random::Secure.hex(4)}"
    first = connect(stalled).tap(&.subscribe(topic))
    second = connect(healthy).tap(&.subscribe(topic))

    started = Time.instant
    50.times { |i| Azu::PubSub.broadcast(topic, "m#{i}") }

    (Time.instant - started).should be < 1.second
    wait_until { healthy.texts.size == 50 }.should be_true
    healthy.texts.should eq Array.new(50) { |i| "m#{i}" }
    stalled.texts.should be_empty
  ensure
    first.try(&.teardown)
    second.try(&.teardown)
    stalled.try(&.close)
  end

  it "closes a peer that lets its outbox fill, and goes on without it" do
    with_outbox_capacity(8) do
      peer = OutboxSpecPeer.new.tap(&.stalled=(true))
      channel = connect(peer)

      100.times { |i| channel.send("m#{i}") }

      wait_until(3.seconds) { peer.closed? }.should be_true
      wait_until { channel.torn_down? }.should be_true
      channel.send("late") # dropped, and no error
    end
  end

  it "says 1013 to the peer whose outbox filled, when the peer reads again" do
    with_outbox_capacity(8) do
      peer = OutboxSpecPeer.new.tap(&.stalled=(true))
      channel = connect(peer)
      channel.send("m0")
      # else the writer, on another thread, may have m0 but not have begun to write it: it is dropped with the backlog
      wait_until { peer.holding_write? }.should be_true
      (1...100).each { |i| channel.send("m#{i}") }

      peer.stalled = false

      wait_until { !peer.close_code.nil? }.should be_true
      peer.close_code.should eq 1013
      peer.texts.should eq ["m0"] # the frame that was being written; the backlog is dropped
    end
  end

  it "returns from close while a write is waiting for the peer" do
    peer = OutboxSpecPeer.new.tap(&.stalled=(true))
    channel = connect(peer)
    channel.send("stuck")
    Fiber.yield

    started = Time.instant
    channel.close(HTTP::WebSocket::CloseCode::GoingAway, "bye")

    (Time.instant - started).should be < 100.milliseconds
  ensure
    peer.try(&.close)
  end

  it "writes what one fiber sends in a burst, in order, though the burst is longer than the outbox" do
    peer = OutboxSpecPeer.new
    channel = connect(peer)

    1000.times { |i| channel.send("m#{i}") }

    wait_until { peer.texts.size == 1000 }.should be_true
    peer.texts.should eq Array.new(1000) { |i| "m#{i}" }
    peer.close_code.should be_nil
  end

  it "writes the frames queued before a close, then the close frame" do
    peer = OutboxSpecPeer.new
    channel = connect(peer)

    channel.send("one")
    channel.send("two")
    channel.close(HTTP::WebSocket::CloseCode::GoingAway, "bye")
    channel.send("three")

    wait_until { !peer.close_code.nil? }.should be_true
    peer.frames.map(&.[0]).should eq [1_u8, 1_u8, 8_u8]
    peer.texts.should eq ["one", "two"]
    peer.close_code.should eq 1001
  end

  it "sends the bytes as they were when send was called" do
    peer = OutboxSpecPeer.new
    channel = connect(peer)
    buffer = Bytes[1, 2, 3]

    channel.send(buffer)
    buffer.fill(9_u8)

    wait_until { peer.frames.size == 1 }.should be_true
    peer.frames.first.should eq({2_u8, Bytes[1, 2, 3]})
  end

  it "tears the channel down and closes the connection when a write fails" do
    peer = OutboxSpecPeer.new.tap(&.broken=(true))
    channel = connect(peer)
    channel.subscribe("outbox:broken")

    channel.send("lost")

    wait_until { channel.torn_down? }.should be_true
    peer.closed?.should be_true
  end

  it "cuts a close reason to what a control frame may carry" do
    peer = OutboxSpecPeer.new
    channel = connect(peer)

    channel.close(HTTP::WebSocket::CloseCode::PolicyViolation, "x" * 300)

    wait_until { !peer.close_code.nil? }.should be_true
    peer.frames.first[1].size.should eq 125
    peer.close_code.should eq 1008
  end

  it "cuts a long close reason between two characters" do
    peer = OutboxSpecPeer.new
    channel = connect(peer)

    channel.close(HTTP::WebSocket::CloseCode::PolicyViolation, "\u20ac" * 100)

    wait_until { !peer.close_code.nil? }.should be_true
    String.new(peer.frames.first[1][2..]).should eq "\u20ac" * 41
  end

  it "keeps the frames of many fibers whole" do
    peer = OutboxSpecPeer.new
    channel = connect(peer)
    done = ::Channel(Nil).new

    8.times do |fiber|
      spawn do
        50.times { |i| channel.send("f#{fiber}:#{i}:#{"x" * 200}"); Fiber.yield if i % 7 == 0 }
        done.send(nil)
      end
    end
    8.times { done.receive }

    wait_until { peer.texts.size == 400 }.should be_true
    peer.texts.all?(&.matches?(/\Af\d:\d+:x{200}\z/)).should be_true
    8.times do |fiber|
      peer.texts.select(&.starts_with?("f#{fiber}:")).map(&.split(':')[1].to_i).should eq (0...50).to_a
    end
  end

  it "starts no fiber for a connection that never sends" do
    socket = HTTP::WebSocket.new(IO::Memory.new)
    outbox = Azu::Channel::Outbox.new(socket, 4) { |_| }

    outbox.writing?.should be_false
    outbox.finish
    outbox.stopped?.should be_true
    outbox.push("late").should be_true
    outbox.writing?.should be_false
  end

  it "says the queue is full only when the writer cannot take a frame" do
    peer = OutboxSpecPeer.new.tap(&.stalled=(true))
    socket = HTTP::WebSocket.new(peer)
    stopped = ::Channel(Exception?).new(1)
    outbox = Azu::Channel::Outbox.new(socket, 2) { |error| stopped.send(error) }

    results = Array.new(5) { |i| outbox.push("m#{i}") }

    results.should eq [true, true, true, false, false] # one being written, two waiting
    outbox.close(HTTP::WebSocket::CloseCode::TryAgainLater, "outbox full", discard: true).should be_true
    outbox.close(HTTP::WebSocket::CloseCode::NormalClosure).should be_false
    peer.close
    stopped.receive.should be_a(IO::Error)
    outbox.stopped?.should be_true
  end

  it "stops waiting for a peer that reads slower than it is sent to, once the waits add up" do
    peer = OutboxSpecPeer.new.tap(&.stalled=(true))
    socket = HTTP::WebSocket.new(peer)
    outbox = Azu::Channel::Outbox.new(socket, 1) { |_error| }
    budget = Azu::Channel::Outbox::FULL_BUDGET

    started = Time.instant
    refused = 0
    200.times { |i| refused += 1 unless outbox.push("m#{i}") }

    # Without the budget every refused push waits FULL_GRACE: 198 of them are a second
    refused.should eq 198
    (Time.instant - started).should be < budget * 3
  ensure
    peer.try(&.close)
  end

  it "ends the writer, and says why, when a write fails with something that is no IO::Error" do
    peer = OutboxSpecPeer.new.tap(&.failure=(ArgumentError.new("not an IO::Error")))
    stopped = ::Channel(Exception?).new(1)
    outbox = Azu::Channel::Outbox.new(HTTP::WebSocket.new(peer), 4) { |error| stopped.send(error) }

    outbox.push("m")

    select
    when error = stopped.receive
      error.should be_a(ArgumentError)
    when timeout(2.seconds)
      fail "the writer did not report the failed write"
    end
    outbox.stopped?.should be_true
  end
end

describe "Azu::ServerLimits.abort" do
  it "ends a connection while a fiber is stuck writing to a peer that does not read" do
    server = TCPServer.new("127.0.0.1", 0)
    client = TCPSocket.new("127.0.0.1", server.local_address.port)
    accepted = server.accept
    accepted.sync = false # as HTTP::Server leaves it: close would flush, behind the stuck write

    failed = ::Channel(Exception?).new(1)
    spawn do
      chunk = Bytes.new(8 * 1024)                    # smaller than the buffer, as a WebSocket frame: the flush is what waits
      loop { accepted.write(chunk); accepted.flush } # fills the peer's window, then waits
    rescue ex
      failed.send(ex)
    end
    sleep 200.milliseconds # the writer is waiting now

    started = Time.instant
    Azu::ServerLimits.abort(accepted)

    select
    when error = failed.receive
      error.should be_a(IO::Error)
    when timeout(3.seconds)
      fail "the write was still waiting 3 seconds after the abort"
    end
    (Time.instant - started).should be < 1.second
    accepted.closed?.should be_true
  ensure
    client.try(&.close)
    server.try(&.close)
  end
end
