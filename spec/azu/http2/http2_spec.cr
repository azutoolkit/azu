require "../../spec_helper"
require "../../../src/azu/http2/http2"
require "openssl"
require "file_utils"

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

  struct NoInput
    include Azu::Request
  end

  struct Said
    include Azu::Response

    def initialize(@text : String)
    end

    def render
      @text
    end
  end

  struct Hinting
    include Azu::Endpoint(NoInput, Said)

    def call : Said
      sent = early_hints("</app.css>; rel=preload; as=style", "<https://cdn.example.com>; rel=preconnect")
      Said.new("hints sent: #{sent}")
    end
  end

  # Fails after a part of its body is out.
  struct Cut
    include Azu::Routable

    def call(context : HTTP::Server::Context)
      context.response << "partial"
      context.response.flush
      raise "the rest is missing"
    end
  end

  struct ThreadName
    include Azu::Routable

    def call(context : HTTP::Server::Context)
      context.response << Thread.current.name.to_s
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

  # One certificate for each run: one kept from an earlier run may have expired.
  class_getter certificate : {String, String} do
    directory = File.tempname("azu_http2_spec_tls")
    Dir.mkdir(directory)
    at_exit { FileUtils.rm_rf(directory) }
    key = "#{directory}/key.pem"
    cert = "#{directory}/cert.pem"
    # the tool runs with its own libraries, whichever OpenSSL the specs are linked to
    Process.run("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "2", "-subj", "/CN=localhost"],
      env: {"LD_LIBRARY_PATH" => nil}, output: Process::Redirect::Close, error: Process::Redirect::Close)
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
    app.router.get "/cut", Cut.new
    app.router.get "/thread", ThreadName.new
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

  # A small HTTP/2 client: enough to send requests and read their answers.
  class Client
    alias Frame = ::HTTP2::Frame

    class Answer
      property status = ""
      getter headers = HTTP::Headers.new
      getter body = IO::Memory.new
      # Status and links of the 1xx answers that came first.
      getter interim = [] of {String, Array(String)}
      property? ended = false
    end

    getter? told_to_go_away = false
    @encoder = ::HTTP2::HPACK::Encoder.new
    @decoder = ::HTTP2::HPACK::Decoder.new
    @answers = Hash(UInt32, Answer).new { |hash, id| hash[id] = Answer.new }
    @next_id = 1_u32

    def initialize(@io : IO)
      @io << ::HTTP2::PREFACE
      Frame.write_settings(@io, [] of {UInt16, UInt32})
      @io.flush
    end

    # Sends a request; returns its stream.
    def request(method : String, path : String, body : String? = nil) : UInt32
      id = @next_id
      @next_id += 2
      fields = [{":method", method}, {":scheme", "https"}, {":authority", "localhost"}, {":path", path}]
      Frame.write_headers(@io, id, @encoder.encode(fields), body.nil?, 16_384)
      Frame.write(@io, Frame::Type::DATA, Frame::Flag::END_STREAM, id, body.to_slice) if body
      @io.flush
      id
    end

    # Reads frames until the stream has its whole answer: {status, headers, body}.
    def response(id : UInt32) : {String, HTTP::Headers, String}
      answer = @answers[id]
      until answer.ended?
        read || raise "the connection ended before the answer"
      end
      {answer.status, answer.headers, answer.body.to_s}
    end

    def interim(id : UInt32) : Array({String, Array(String)})
      @answers[id].interim
    end

    def get(path : String) : {String, HTTP::Headers, String}
      response(request("GET", path))
    end

    # Reads frames until the server says it is closing the connection, or closes it.
    def wait_for_goaway : Bool
      until told_to_go_away?
        read || break
      end
      told_to_go_away?
    end

    def close : Nil
      @io.close
    rescue IO::Error | OpenSSL::Error
    end

    private def read : Bool
      head = Bytes.new(9)
      return false unless @io.read_fully?(head)
      header = Frame::Header.parse(head)
      payload = Bytes.new(header.length)
      @io.read_fully(payload)
      handle(header, payload)
      true
    end

    private def handle(header : Frame::Header, payload : Bytes) : Nil
      case header.type
      when Frame::Type::GOAWAY then @told_to_go_away = true
      when Frame::Type::SETTINGS, Frame::Type::PING
        acknowledge(header, payload) if header.flags & Frame::Flag::ACK == 0
      when Frame::Type::HEADERS
        answer = @answers[header.stream_id]
        if answer.status.starts_with?('1')
          answer.interim << {answer.status, answer.headers.get("link")}
          answer.headers.clear
        end
        @decoder.decode(payload).fields.each do |name, value|
          name == ":status" ? (@answers[header.stream_id].status = value) : @answers[header.stream_id].headers.add(name, value)
        end
        ended(header)
      when Frame::Type::DATA
        @answers[header.stream_id].body.write(payload)
        ended(header)
      when Frame::Type::RST_STREAM then raise "stream #{header.stream_id} was reset"
      end
    end

    private def ended(header : Frame::Header) : Nil
      @answers[header.stream_id].ended = true if header.flags & Frame::Flag::END_STREAM != 0
    end

    private def acknowledge(header : Frame::Header, payload : Bytes) : Nil
      Frame.write(@io, header.type, Frame::Flag::ACK, 0_u32, header.type == Frame::Type::PING ? payload : Bytes.empty)
      @io.flush
    end
  end

  # An HTTP/2 client connected to *app*, its preface sent.
  def self.h2(app : Azu::App) : Client
    socket = tls(app, "h2")
    socket.alpn_protocol.should eq("h2")
    Client.new(socket)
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
      client = HTTP2Spec.h2(app)

      status, headers, body = client.response(client.request("POST", "/echo?a=1", "payload"))
      status.should eq("200")
      body.should eq("POST /echo?a=1 HTTP/2.0 host=localhost peer=Socket::IPAddress body=payload")
      headers["x-custom"].should eq("kept")
      # the default stack ran: request id, security headers (HSTS, as the app terminates TLS)
      headers["x-request-id"]?.should_not be_nil
      headers["strict-transport-security"]?.should_not be_nil
      headers.has_key?("connection").should be_false

      # the router's own answers, and several requests on the one connection
      status, _, _ = client.get("/missing")
      status.should eq("404")
      status, _, body = client.response(client.request("HEAD", "/echo"))
      status.should eq("200")
      body.should be_empty
    ensure
      client.try(&.close)
      HTTP2Spec.stop(app, finished)
    end
  end

  it "resets the stream of a response that fails after its headers are out, and keeps the connection" do
    app = HTTP2Spec.app
    finished = HTTP2Spec.boot(app)
    begin
      client = HTTP2Spec.h2(app)
      expect_raises(Exception, "was reset") { client.get("/cut") }
      status, _, _ = client.get("/echo")
      status.should eq("200")
    ensure
      client.try(&.close)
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

  it "sends early hints over HTTP/2, and only the links with the response over HTTP/1.1" do
    app = HTTP2Spec.app
    app.router.get "/hints", HTTP2Spec::Hinting.new
    finished = HTTP2Spec.boot(app)
    links = ["</app.css>; rel=preload; as=style", "<https://cdn.example.com>; rel=preconnect"]
    begin
      client = HTTP2Spec.h2(app)
      stream = client.request("GET", "/hints")
      status, headers, body = client.response(stream)
      client.interim(stream).should eq([{"103", links}])
      {status, headers.get("link"), body}.should eq({"200", links, "hints sent: true"})

      socket = HTTP2Spec.tls(app, "http/1.1")
      socket << "GET /hints HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
      socket.flush
      answer = socket.gets_to_end
      answer.should start_with("HTTP/1.1 200")
      answer.should contain("Link: </app.css>; rel=preload; as=style")
      answer.should end_with("hints sent: false")
    ensure
      client.try(&.close)
      HTTP2Spec.stop(app, finished)
    end
  end

  it "holds HTTP/2 clients to the pace of SERVER_MIN_BODY_RATE" do
    Azu::HTTP2::Configuration.new.min_transfer_rate.should eq(1024)
    ENV["SERVER_MIN_BODY_RATE"] = "0"
    Azu::HTTP2::Configuration.new.min_transfer_rate.should eq(0)
  ensure
    ENV.delete("SERVER_MIN_BODY_RATE")
  end

  it "applies the HTTP/2 timeouts, not the HTTP/1 request clock, to an HTTP/2 connection" do
    app = HTTP2Spec.app
    # an HTTP/1 connection this quiet would be cut after 0.2 s
    app.config.limits.header_timeout = 0.2.seconds
    app.config.limits.keep_alive_timeout = 0.2.seconds
    app.config.limits.read_timeout = 0.2.seconds
    finished = HTTP2Spec.boot(app)
    begin
      client = HTTP2Spec.h2(app)
      client.get("/echo")[0].should eq("200")
      sleep 0.6.seconds
      client.get("/echo")[0].should eq("200")
    ensure
      client.try(&.close)
      HTTP2Spec.stop(app, finished)
    end
  end

  it "closes an idle HTTP/2 connection after config.http2.idle_timeout" do
    app = HTTP2Spec.app
    app.config.http2.idle_timeout = 0.2.seconds
    finished = HTTP2Spec.boot(app)
    begin
      client = HTTP2Spec.h2(app)
      client.get("/echo")[0].should eq("200")
      client.wait_for_goaway.should be_true
    ensure
      client.try(&.close)
      HTTP2Spec.stop(app, finished)
    end
  end

  it "counts HTTP/2 connections against max_connections" do
    app = HTTP2Spec.app
    app.config.limits.max_connections = 1
    finished = HTTP2Spec.boot(app)
    begin
      client = HTTP2Spec.h2(app)
      client.get("/echo")[0].should eq("200")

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
      client.try(&.close)
      HTTP2Spec.stop(app, finished)
    end
  end

  it "lets the requests in flight finish when the app stops, and tells the client to go away" do
    app = HTTP2Spec.app
    finished = HTTP2Spec.boot(app)
    client = HTTP2Spec.h2(app)
    begin
      stream = client.request("GET", "/slow")
      HTTP2Spec::ENTERED.receive

      stopped = ::Channel(Bool).new(1)
      spawn { stopped.send(app.stop(3.seconds)) }
      sleep 50.milliseconds
      HTTP2Spec::GATE.send(nil)

      status, _, body = client.response(stream)
      status.should eq("200")
      body.should eq("finished")
      stopped.receive.should be_true
      client.wait_for_goaway.should be_true
    ensure
      client.try(&.close)
      select
      when finished.receive
      when timeout(5.seconds)
        raise "the app did not stop"
      end
    end
  end

  {% unless flag?(:preview_mt) || flag?(:without_mt) %}
    it "serves each HTTP/2 connection on one of config.threads, and waits for the requests of all" do
      app = HTTP2Spec.app
      app.config.threads = 2
      finished = HTTP2Spec.boot(app)
      clients = Array.new(2) { HTTP2Spec.h2(app) }
      begin
        places = clients.map(&.get("/thread")[2])
        places.uniq.size.should eq(2)
        places.each(&.should(start_with("azu-http-")))
        clients.map(&.get("/thread")[2]).should eq(places)

        streams = clients.map(&.request("GET", "/slow"))
        2.times { HTTP2Spec::ENTERED.receive }
        stopped = ::Channel(Bool).new(1)
        spawn { stopped.send(app.stop(3.seconds)) }
        sleep 50.milliseconds
        2.times { HTTP2Spec::GATE.send(nil) }
        clients.zip(streams) { |client, stream| client.response(stream)[2].should eq("finished") }
        stopped.receive.should be_true
      ensure
        clients.each(&.close)
        select
        when finished.receive
        when timeout(5.seconds)
          raise "the app did not stop"
        end
      end
    end
  {% end %}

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
          client = HTTP2Spec::Client.new(tcp)
          status, _, body = client.get("/echo")
          status.should eq("200")
          body.should contain("HTTP/2.0")
        else
          tcp << ::HTTP2::PREFACE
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
