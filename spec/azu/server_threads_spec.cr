require "../spec_helper"
require "http/client"
require "file_utils"

# `config.threads`: every connection is served on one of several threads, with all its fibers.
module ServerThreadsSpec
  # Says which thread it runs on. Holds the request while `hold?`, so several are open at once.
  struct Where
    include Azu::Routable

    ENTERED = ::Channel(Nil).new(64)
    GATE    = ::Channel(Nil).new

    def initialize(@hold = false)
    end

    def call(context : HTTP::Server::Context)
      if @hold
        ENTERED.send(nil)
        GATE.receive?
      end
      context.response << Thread.current.name.to_s
      context
    end
  end

  # Stays silent, so its first frame is a broadcast from another thread.
  class Listener < Azu::Channel
    class_property? joined = false
    class_getter closed = ::Channel(String?).new(4)

    def self.outbox_capacity : Int32
      4
    end

    def on_connect
      subscribe "server-threads"
      Listener.joined = true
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

    def teardown : Nil
      Listener.closed.send(Thread.current.name) unless torn_down?
      super
    end
  end

  class_getter certificate : {String, String} do
    directory = File.tempname("azu_threads_spec_tls")
    Dir.mkdir(directory)
    at_exit { FileUtils.rm_rf(directory) }
    key = "#{directory}/key.pem"
    cert = "#{directory}/cert.pem"
    Process.run("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "2", "-subj", "/CN=localhost"],
      env: {"LD_LIBRARY_PATH" => nil}, output: Process::Redirect::Close, error: Process::Redirect::Close)
    {cert, key}
  end

  def self.app(threads : Int32, tls : Bool = false) : Azu::App
    app = Azu::App.new
    app.config.host = "127.0.0.1"
    app.config.port = 0
    app.config.threads = threads
    app.config.ssl_cert, app.config.ssl_key = certificate if tls
    app.router.get "/where", Where.new
    app.router.get "/hold", Where.new(hold: true)
    app.router.ws "/listen", Listener
    app
  end

  def self.serving(app : Azu::App, &) : Nil
    finished = ::Channel(Nil).new
    spawn(name: "server-threads-spec") do
      app.start(app.default_handlers, signals: false, teardown: false)
    ensure
      finished.send(nil)
    end
    wait_until { app.address }.should be_true
    begin
      yield app.address.not_nil!.port
    ensure
      app.stop(2.seconds)
      select
      when finished.receive
      when timeout(5.seconds)
        raise "the app did not stop"
      end
    end
  end

  def self.connect(port : Int32, tls : Bool = false) : IO
    tcp = TCPSocket.new("127.0.0.1", port)
    tcp.read_timeout = 10.seconds
    return tcp unless tls
    context = OpenSSL::SSL::Context::Client.new
    context.verify_mode = OpenSSL::SSL::VerifyMode::NONE
    OpenSSL::SSL::Socket::Client.new(tcp, context, sync_close: true, hostname: "localhost")
  end

  # Opens the WebSocket by hand: these clients decide when they read.
  def self.listen(port : Int32, tls : Bool = false) : IO
    Listener.joined = false
    io = connect(port, tls)
    io << "GET /listen HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" \
          "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
    io.flush
    io.gets.to_s.should contain("101")
    while line = io.gets
      break if line.empty?
    end
    wait_until { Listener.joined? }.should be_true
    sleep 20.milliseconds # the server's reader waits for the client by now
    io
  end

  # The payload of the next text frame.
  def self.frame(io : IO) : String
    io.read_byte.should eq(0x81)
    size = io.read_byte.not_nil!.to_u64
    size = io.read_bytes(UInt16, IO::ByteFormat::BigEndian).to_u64 if size == 126
    size = io.read_bytes(UInt64, IO::ByteFormat::BigEndian) if size == 127
    io.read_string(size)
  end
end

describe "config.threads" do
  it "is 1 by default, on the thread the server listens on" do
    app = ServerThreadsSpec.app(threads: 1)
    app.config.threads.should eq(1)
    Azu::Configuration.new.threads.should eq(1)
    app.server.should_not be_a(Azu::ThreadedServer)
  end

  it "comes from SERVER_THREADS" do
    ENV["SERVER_THREADS"] = "3"
    Azu::Configuration.new.threads.should eq(3)
  ensure
    ENV.delete("SERVER_THREADS")
  end

  it "stops the boot below 1" do
    app = ServerThreadsSpec.app(threads: 0)
    expect_raises(Azu::Configuration::BootError, "threads (SERVER_THREADS) must be at least 1, not 0") { app.config.check_boot }
  end

  {% unless flag?(:preview_mt) || flag?(:without_mt) %}
    it "spreads connections evenly, and keeps each on its thread" do
      ServerThreadsSpec.serving(ServerThreadsSpec.app(threads: 2)) do |port|
        clients = Array.new(6) { HTTP::Client.new("127.0.0.1", port) }
        first = clients.map(&.get("/where").body)
        first.tally.values.should eq([3, 3])
        first.each(&.should(start_with("azu-http-")))
        clients.map(&.get("/where").body).should eq(first)
        clients.each(&.close)
      end
    end

    it "gives a new connection to the thread with the fewest" do
      ServerThreadsSpec.serving(ServerThreadsSpec.app(threads: 2)) do |port|
        clients = Array.new(4) { HTTP::Client.new("127.0.0.1", port) }
        places = clients.map(&.get("/where").body)
        places.each_with_index { |place, index| clients[index].close if place == places[0] }
        sleep 50.milliseconds
        fresh = Array.new(2) { HTTP::Client.new("127.0.0.1", port) }
        fresh.map(&.get("/where").body).should eq([places[0], places[0]])
        (clients + fresh).each(&.close)
      end
    end

    it "waits for the requests of all threads when it stops" do
      app = ServerThreadsSpec.app(threads: 2)
      answers = ::Channel(String).new(4)
      ServerThreadsSpec.serving(app) do |port|
        4.times { spawn { answers.send(HTTP::Client.get("http://127.0.0.1:#{port}/hold").body) } }
        4.times { ServerThreadsSpec::Where::ENTERED.receive }
        stopped = ::Channel(Bool).new(1)
        spawn { stopped.send(app.stop(5.seconds)) }
        sleep 50.milliseconds
        ServerThreadsSpec::Where::GATE.close
        stopped.receive.should be_true
        Array.new(4) { answers.receive }.tally.values.should eq([2, 2])
      end
    end

    {false, true}.each do |tls|
      it "writes a broadcast from another thread to a WebSocket whose client reads slowly#{" (TLS)" if tls}" do
        ServerThreadsSpec.serving(ServerThreadsSpec.app(threads: 2, tls: tls)) do |port|
          io = ServerThreadsSpec.listen(port, tls)
          # more than the sockets hold: the writer has to wait for the client
          Azu::PubSub.broadcast("server-threads", "x" * 20_000_000)
          sleep 100.milliseconds
          ServerThreadsSpec.frame(io).should eq("x" * 20_000_000)
          Azu::PubSub.broadcast("server-threads", "still here")
          ServerThreadsSpec.frame(io).should eq("still here")
          io.close
          ServerThreadsSpec::Listener.closed.receive
        end
      end

      it "gives up a client that stopped reading on the thread that serves it#{" (TLS)" if tls}" do
        ServerThreadsSpec.serving(ServerThreadsSpec.app(threads: 2, tls: tls)) do |port|
          io = ServerThreadsSpec.listen(port, tls)
          8.times { Azu::PubSub.broadcast("server-threads", "x" * 5_000_000) }
          select
          when thread = ServerThreadsSpec::Listener.closed.receive
            thread.to_s.should start_with("azu-http-")
          when timeout(5.seconds)
            fail "the client was kept"
          end
          io.close rescue nil
        end
      end
    end
  {% end %}
end
