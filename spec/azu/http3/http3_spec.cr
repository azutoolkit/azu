require "../../spec_helper"
require "../../../src/azu/http3/http3"
require "openssl"
require "file_utils"

# An app served over HTTP/3 beside HTTP/1.1, through the same handlers and router.
module HTTP3Spec
  alias Wire = ::HTTP3::Wire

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

  # Fails after a part of its body is out.
  struct Cut
    include Azu::Routable

    def call(context : HTTP::Server::Context)
      context.response << "partial"
      context.response.flush
      raise "the rest is missing"
    end
  end

  # One certificate for each run: one kept from an earlier run may have expired.
  class_getter certificate : {String, String} do
    directory = File.tempname("azu_http3_spec_tls")
    Dir.mkdir(directory)
    at_exit { FileUtils.rm_rf(directory) }
    key = "#{directory}/key.pem"
    cert = "#{directory}/cert.pem"
    # the tool runs with its own libraries, whichever OpenSSL the specs are linked to
    Process.run("openssl", ["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-keyout", key, "-out", cert,
                            "-days", "2", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost"],
      env: {"LD_LIBRARY_PATH" => nil}, output: Process::Redirect::Close, error: Process::Redirect::Close)
    {cert, key}
  end

  def self.app(tls : Bool = true, enabled : Bool = true) : Azu::App
    app = Azu::App.new
    app.config.host = "127.0.0.1"
    app.config.port = 0
    app.config.ssl_cert, app.config.ssl_key = certificate if tls
    app.config.http3.enabled = enabled
    app.router.get "/echo", Echo.new
    app.router.post "/echo", Echo.new
    app.router.get "/slow", Slow.new
    app.router.get "/cut", Cut.new
    app
  end

  def self.boot(app : Azu::App) : ::Channel(Nil)
    finished = ::Channel(Nil).new
    spawn(name: "http3-spec") do
      app.start(app.default_handlers, signals: false, teardown: false)
    ensure
      finished.send(nil)
    end
    wait_until { app.address }.should be_true
    finished
  end

  def self.stop(app : Azu::App, finished : ::Channel(Nil)) : Nil
    app.stop(1.second)
    select
    when finished.receive
    when timeout(5.seconds)
      raise "the app did not stop"
    end
  end

  # A QUIC connection to *app* that speaks HTTP/3: its control stream is open.
  def self.connect(app : Azu::App) : ::QUIC::Client
    context = OpenSSL::SSL::Context::Client.new
    context.ca_certificates = certificate[0]
    client = ::QUIC::Client.connect("127.0.0.1", app.http3_address.not_nil!.port, context, "h3", hostname: "localhost")
    control = client.connection.open_stream(bidirectional: false)
    control.write(Bytes[0x00, 0x04, 0x00])
    client
  end

  # Sends a request; returns its stream.
  def self.request(client : ::QUIC::Client, method : String, path : String, body : String? = nil) : ::QUIC::Stream
    stream = client.connection.open_stream
    stream.read_timeout = 5.seconds
    fields = [{":method", method}, {":scheme", "https"}, {":authority", "localhost"}, {":path", path}]
    stream.write(Wire.frame(Wire::HEADERS, ::QPACK::Encoder.encode(fields)))
    stream.write(Wire.frame(Wire::DATA, body.to_slice)) if body
    stream.close_write
    stream
  end

  # Reads the whole answer of *stream*: {status, headers, body}.
  def self.response(stream : ::QUIC::Stream) : {String, Hash(String, String), String}
    status = ""
    headers = {} of String => String
    body = IO::Memory.new
    while type = Wire.varint?(stream)
      payload = Bytes.new(Wire.varint(stream).to_i)
      stream.read_fully(payload)
      if type == Wire::HEADERS
        ::QPACK::Decoder.decode(payload, 65_536).each do |name, value|
          name == ":status" ? (status = value) : (headers[name] = value)
        end
      elsif type == Wire::DATA
        body.write(payload)
      end
    end
    {status, headers, body.to_s}
  end

  # An HTTP/1.1 request to the app's TLS listener; the response.
  def self.http1(app : Azu::App, path : String) : HTTP::Client::Response
    context = OpenSSL::SSL::Context::Client.new
    context.ca_certificates = certificate[0]
    client = HTTP::Client.new("localhost", app.address.not_nil!.port, tls: context)
    begin
      client.get(path)
    ensure
      client.close
    end
  end
end

describe "azu/http3" do
  it "is off unless it is turned on" do
    Azu::HTTP3::Configuration.new.enabled?.should be_false
    app = HTTP3Spec.app(enabled: false)
    finished = HTTP3Spec.boot(app)
    begin
      app.http3.should be_nil
      app.http3_address.should be_nil
      HTTP3Spec.http1(app, "/echo").headers.has_key?("Alt-Svc").should be_false
    ensure
      HTTP3Spec.stop(app, finished)
    end
  end

  it "asks clients for the pace the other protocols do" do
    Azu::HTTP3::Configuration.new.min_transfer_rate.should eq(1024)
    ENV["SERVER_MIN_BODY_RATE"] = "4096"
    Azu::HTTP3::Configuration.new.min_transfer_rate.should eq(4096)
  ensure
    ENV.delete("SERVER_MIN_BODY_RATE")
  end

  it "refuses to start without TLS" do
    app = HTTP3Spec.app(tls: false)
    expect_raises(Azu::Configuration::BootError, /HTTP\/3 needs TLS/) do
      app.start(app.default_handlers, signals: false, teardown: false)
    end
    app.address.should be_nil
  end

  if ::HTTP3::Server.available?
    it "serves HTTP/3 on the port of the TLS listener, through the app's handlers and router" do
      app = HTTP3Spec.app
      finished = HTTP3Spec.boot(app)
      begin
        app.http3_address.not_nil!.port.should eq(app.address.not_nil!.port)
        client = HTTP3Spec.connect(app)

        status, headers, body = HTTP3Spec.response(HTTP3Spec.request(client, "POST", "/echo?a=1", "payload"))
        status.should eq("200")
        body.should eq("POST /echo?a=1 HTTP/3.0 host=localhost peer=Socket::IPAddress body=payload")
        headers["x-custom"].should eq("kept")
        # the default stack ran: request id, security headers (HSTS, as the app terminates TLS)
        headers["x-request-id"]?.should_not be_nil
        headers["strict-transport-security"]?.should_not be_nil
        headers.has_key?("connection").should be_false
        # a client that is on HTTP/3 is not told to come to HTTP/3
        headers.has_key?("alt-svc").should be_false

        status, _, _ = HTTP3Spec.response(HTTP3Spec.request(client, "GET", "/nothing-here"))
        status.should eq("404")
        client.close
      ensure
        HTTP3Spec.stop(app, finished)
      end
    end

    it "resets the stream of a response that fails after its headers are out, and keeps the connection" do
      app = HTTP3Spec.app
      finished = HTTP3Spec.boot(app)
      begin
        client = HTTP3Spec.connect(app)
        expect_raises(::QUIC::StreamError, "reset") { HTTP3Spec.response(HTTP3Spec.request(client, "GET", "/cut")) }
        status, _, _ = HTTP3Spec.response(HTTP3Spec.request(client, "GET", "/echo"))
        status.should eq("200")
        client.close
      ensure
        HTTP3Spec.stop(app, finished)
      end
    end

    it "tells HTTP/1.1 clients where HTTP/3 is" do
      app = HTTP3Spec.app
      app.config.http3.alt_svc_max_age = 1.hour
      finished = HTTP3Spec.boot(app)
      begin
        response = HTTP3Spec.http1(app, "/echo")
        response.status_code.should eq(200)
        response.headers["Alt-Svc"].should eq(%(h3=":#{app.http3_address.not_nil!.port}"; ma=3600))
        response.body.should contain("HTTP/1.1")
      ensure
        HTTP3Spec.stop(app, finished)
      end
    end

    it "tells clients to forget HTTP/3 when its socket fails" do
      app = HTTP3Spec.app
      finished = HTTP3Spec.boot(app)
      begin
        app.http3.not_nil!.quic.@socket.not_nil!.close
        wait_until { app.http3_address.nil? }.should be_true
        HTTP3Spec.http1(app, "/echo").headers["Alt-Svc"].should eq("clear")
      ensure
        HTTP3Spec.stop(app, finished)
      end
      app.alt_svc.should be_nil
    end

    it "advertises the port it is told to" do
      app = HTTP3Spec.app
      app.config.http3.advertised_port = 443
      finished = HTTP3Spec.boot(app)
      begin
        HTTP3Spec.http1(app, "/echo").headers["Alt-Svc"].should start_with(%(h3=":443";))
      ensure
        HTTP3Spec.stop(app, finished)
      end
    end

    it "serves the requests in flight when the app stops, then closes the connections" do
      app = HTTP3Spec.app
      finished = HTTP3Spec.boot(app)
      client = HTTP3Spec.connect(app)
      stream = HTTP3Spec.request(client, "GET", "/slow")
      HTTP3Spec::ENTERED.receive

      stopped = ::Channel(Bool).new
      spawn { stopped.send(app.stop(5.seconds)) }
      sleep 100.milliseconds
      HTTP3Spec::GATE.send(nil)

      status, _, body = HTTP3Spec.response(stream)
      status.should eq("200")
      body.should eq("finished")
      stopped.receive.should be_true
      finished.receive
      wait_until { !client.connection.open? }.should be_true
      client.connection.close_error.not_nil!.code.should eq(::HTTP3::Code::NO_ERROR.value)
      app.http3_address.should be_nil
    end

    it "applies config.http3 to the server" do
      app = HTTP3Spec.app
      app.config.http3.max_field_section_size = 300
      app.config.http3.retry = ::QUIC::Server::Retry::Always
      finished = HTTP3Spec.boot(app)
      begin
        client = HTTP3Spec.connect(app) # through a Retry packet
        stream = client.connection.open_stream
        stream.read_timeout = 5.seconds
        fields = [{":method", "GET"}, {":scheme", "https"}, {":authority", "localhost"}, {":path", "/echo"}, {"x-large", "ÿ" * 400}]
        stream.write(::HTTP3::Wire.frame(::HTTP3::Wire::HEADERS, ::QPACK::Encoder.encode(fields)))
        stream.close_write
        error = expect_raises(::QUIC::StreamError) { HTTP3Spec.response(stream) }
        error.code.should eq(::HTTP3::Code::EXCESSIVE_LOAD.value)
        client.close
      ensure
        HTTP3Spec.stop(app, finished)
      end
    end
  else
    it "refuses to start when the program is linked to an OpenSSL older than 3.5" do
      app = HTTP3Spec.app
      expect_raises(Azu::Configuration::BootError, /OpenSSL 3\.5/) do
        app.start(app.default_handlers, signals: false, teardown: false)
      end
      app.address.should be_nil
    end
  end
end
