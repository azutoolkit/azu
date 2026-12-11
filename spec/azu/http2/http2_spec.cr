require "../../spec_helper"
require "../../../src/azu/http2/http2"
require "openssl"

# An app served over HTTP/2 and HTTP/1.1 on one TLS port, through the same handlers and router.
module HTTP2Spec
  struct Echo
    include Azu::Routable

    def call(context : HTTP::Server::Context)
      request = context.request
      context.response.headers["X-Custom"] = "kept"
      context.response << "#{request.method} #{request.resource} #{request.version} host=#{request.headers["Host"]?} "
      context.response << "peer=#{request.remote_address.class.name} body=#{request.body.try(&.gets_to_end)}"
      context
    end
  end

  ENTERED = ::Channel(Nil).new(4)
  GATE    = ::Channel(Nil).new

  struct Slow
    include Azu::Routable

    def call(context : HTTP::Server::Context)
      ENTERED.send(nil)
      GATE.receive
      context.response << "finished"
      context
    end
  end

  TLS_DIR = Path[Dir.tempdir, "azu_http2_spec_tls"].to_s

  def self.certificate : {String, String}
    Dir.mkdir_p(TLS_DIR)
    key = "#{TLS_DIR}/key.pem"
    cert = "#{TLS_DIR}/cert.pem"
    unless File.exists?(key) && File.exists?(cert)
      Process.run("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "2", "-subj", "/CN=localhost"], output: Process::Redirect::Close, error: Process::Redirect::Close)
    end
    {cert, key}
  end

  def self.app(tls : Bool = true) : Azu::App
    app = Azu::App.new
    app.config.host = "127.0.0.1"
    app.config.port = 0
    app.config.ssl_cert, app.config.ssl_key = certificate if tls
    app.config.http2.linger_timeout = 10.milliseconds
    app.router.get "/echo", Echo.new
    app.router.post "/echo", Echo.new
    app.router.get "/slow", Slow.new
    app
  end

  def self.boot(app : Azu::App) : ::Channel(Nil)
    finished = ::Channel(Nil).new
    spawn(name: "http2-spec") do
      app.start(app.default_handlers, signals: false, teardown: false)
    ensure
      finished.send(nil)
    end
    wait_until { app.address }.should be_true
    finished
  end

  def self.tls(app : Azu::App, protocol : String) : OpenSSL::SSL::Socket::Client
    context = OpenSSL::SSL::Context::Client.new
    context.verify_mode = OpenSSL::SSL::VerifyMode::NONE
    context.alpn_protocol = protocol
    tcp = TCPSocket.new("127.0.0.1", app.address.not_nil!.port)
    tcp.read_timeout = 5.seconds
    socket = OpenSSL::SSL::Socket::Client.new(tcp, context, sync_close: true, hostname: "localhost")
    socket.sync = false
    socket
  end

  # An HTTP/2 client connection to *app*, its preface sent.
  def self.h2(app : Azu::App) : {::HTTP2::Connection, IO}
    socket = tls(app, "h2")
    socket.alpn_protocol.should eq("h2")
    start(socket)
  end

  def self.start(socket : IO) : {::HTTP2::Connection, IO}
    client = ::HTTP2::Connection.new(socket, :client)
    client.write_client_preface
    client.write_settings
    socket.flush
    {client, socket}
  end

  def self.headers(method : String, path : String) : HTTP::Headers
    HTTP::Headers{":method" => method, ":scheme" => "https", ":authority" => "localhost", ":path" => path}
  end

  # Sends a request; returns its stream.
  def self.request(client : ::HTTP2::Connection, io : IO, method : String, path : String, body : String? = nil) : ::HTTP2::Stream
    stream = client.streams.create
    stream.send_headers(headers(method, path), body ? ::HTTP2::Frame::Flags::None : ::HTTP2::Frame::Flags::END_STREAM)
    stream.send_data(body, ::HTTP2::Frame::Flags::END_STREAM) if body
    io.flush
    stream
  end

  # Reads frames until *stream* has its whole answer: {status, headers, body}.
  def self.response(client : ::HTTP2::Connection, stream : ::HTTP2::Stream) : {String, HTTP::Headers, String}
    until stream.state.closed? || stream.state.half_closed_remote?
      client.receive
    end
    {stream.headers[":status"], stream.headers, stream.data.gets_to_end}
  end

  def self.stop(app : Azu::App, finished : ::Channel(Nil)) : Nil
    app.stop(1.second)
    select
    when finished.receive
    when timeout(5.seconds)
      raise "the app did not stop"
    end
  end
end

describe "azu/http2" do
  it "serves HTTP/2 to the clients that negotiate it, through the app's handlers and router" do
    app = HTTP2Spec.app
    finished = HTTP2Spec.boot(app)
    begin
      client, io = HTTP2Spec.h2(app)

      status, headers, body = HTTP2Spec.response(client, HTTP2Spec.request(client, io, "POST", "/echo?a=1", "payload"))
      status.should eq("200")
      body.should eq("POST /echo?a=1 HTTP/2.0 host=localhost peer=Socket::IPAddress body=payload")
      headers["x-custom"].should eq("kept")
      # the default stack ran: request id, security headers (HSTS, as the app terminates TLS)
      headers["x-request-id"]?.should_not be_nil
      headers["strict-transport-security"]?.should_not be_nil
      headers.has_key?("connection").should be_false

      # the router's own answers, and several requests on the one connection
      status, _, _ = HTTP2Spec.response(client, HTTP2Spec.request(client, io, "GET", "/missing"))
      status.should eq("404")
      status, _, body = HTTP2Spec.response(client, HTTP2Spec.request(client, io, "HEAD", "/echo"))
      status.should eq("200")
      body.should be_empty
    ensure
      io.try(&.close) rescue nil
      HTTP2Spec.stop(app, finished)
    end
  end

  it "still serves HTTP/1.1 on the same port" do
    app = HTTP2Spec.app
    finished = HTTP2Spec.boot(app)
    begin
      socket = HTTP2Spec.tls(app, "http/1.1")
      socket << "GET /echo HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
      socket.flush
      answer = socket.gets_to_end
      answer.should start_with("HTTP/1.1 200")
      answer.should contain("GET /echo HTTP/1.1 host=localhost")
    ensure
      socket.try(&.close) rescue nil
      HTTP2Spec.stop(app, finished)
    end
  end

  it "applies the HTTP/2 timeouts, not the HTTP/1 request clock, to an HTTP/2 connection" do
    app = HTTP2Spec.app
    # an HTTP/1 connection this quiet would be cut after 0.2 s
    app.config.limits.header_timeout = 0.2.seconds
    app.config.limits.keep_alive_timeout = 0.2.seconds
    app.config.limits.read_timeout = 0.2.seconds
    finished = HTTP2Spec.boot(app)
    begin
      client, io = HTTP2Spec.h2(app)
      HTTP2Spec.response(client, HTTP2Spec.request(client, io, "GET", "/echo"))[0].should eq("200")
      sleep 0.6.seconds
      HTTP2Spec.response(client, HTTP2Spec.request(client, io, "GET", "/echo"))[0].should eq("200")
    ensure
      io.try(&.close) rescue nil
      HTTP2Spec.stop(app, finished)
    end
  end

  it "closes an idle HTTP/2 connection after config.http2.idle_timeout" do
    app = HTTP2Spec.app
    app.config.http2.idle_timeout = 0.2.seconds
    finished = HTTP2Spec.boot(app)
    begin
      client, io = HTTP2Spec.h2(app)
      HTTP2Spec.response(client, HTTP2Spec.request(client, io, "GET", "/echo"))[0].should eq("200")
      went_away = false
      20.times do
        frame = client.receive
        break went_away = true if frame && frame.type.goaway?
      end
      went_away.should be_true
    ensure
      io.try(&.close) rescue nil
      HTTP2Spec.stop(app, finished)
    end
  end

  it "counts HTTP/2 connections against max_connections" do
    app = HTTP2Spec.app
    app.config.limits.max_connections = 1
    finished = HTTP2Spec.boot(app)
    begin
      client, io = HTTP2Spec.h2(app)
      HTTP2Spec.response(client, HTTP2Spec.request(client, io, "GET", "/echo"))[0].should eq("200")

      # turned away before the TLS handshake, as an HTTP/1 connection over the limit is
      refused = begin
        HTTP2Spec.tls(app, "h2").close
        false
      rescue IO::TimeoutError
        false
      rescue OpenSSL::Error | IO::Error
        true
      end
      refused.should be_true
    ensure
      io.try(&.close) rescue nil
      HTTP2Spec.stop(app, finished)
    end
  end

  it "lets the requests in flight finish when the app stops, and tells the client to go away" do
    app = HTTP2Spec.app
    finished = HTTP2Spec.boot(app)
    client, io = HTTP2Spec.h2(app)
    begin
      stream = HTTP2Spec.request(client, io, "GET", "/slow")
      HTTP2Spec::ENTERED.receive

      stopped = ::Channel(Bool).new(1)
      spawn { stopped.send(app.stop(3.seconds)) }
      sleep 50.milliseconds
      HTTP2Spec::GATE.send(nil)

      status, _, body = HTTP2Spec.response(client, stream)
      status.should eq("200")
      body.should eq("finished")
      stopped.receive.should be_true
      wait_until { client.goaway_last_stream_id }.should be_true
    ensure
      io.try(&.close) rescue nil
      select
      when finished.receive
      when timeout(5.seconds)
        raise "the app did not stop"
      end
    end
  end

  it "does not offer HTTP/2 when config.http2.enabled is off" do
    app = HTTP2Spec.app
    app.config.http2.enabled = false
    finished = HTTP2Spec.boot(app)
    begin
      socket = HTTP2Spec.tls(app, "h2")
      socket.alpn_protocol.should be_nil
    ensure
      socket.try(&.close) rescue nil
      HTTP2Spec.stop(app, finished)
    end
  end

  it "serves HTTP/2 without TLS only when config.http2.cleartext is on" do
    {true, false}.each do |cleartext|
      app = HTTP2Spec.app(tls: false)
      app.config.http2.cleartext = cleartext
      finished = HTTP2Spec.boot(app)
      begin
        tcp = TCPSocket.new("127.0.0.1", app.address.not_nil!.port)
        tcp.read_timeout = 5.seconds
        tcp.sync = false
        if cleartext
          client, io = HTTP2Spec.start(tcp)
          status, _, body = HTTP2Spec.response(client, HTTP2Spec.request(client, io, "GET", "/echo"))
          status.should eq("200")
          body.should contain("HTTP/2.0")
        else
          tcp << ::HTTP2::CLIENT_PREFACE
          tcp.flush
          tcp.gets.to_s.should start_with("HTTP/1.1 ")
        end
      ensure
        tcp.try(&.close) rescue nil
        HTTP2Spec.stop(app, finished)
      end
    end
  end
end
