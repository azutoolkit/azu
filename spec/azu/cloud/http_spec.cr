require "../../spec_helper"
require "../../../src/azu/cloud/http"
require "file_utils"

private def serve(handler : HTTP::Server::Context ->, tls : OpenSSL::SSL::Context::Server? = nil, & : String ->) : Nil
  server = HTTP::Server.new(&handler)
  address = tls ? server.bind_tls("127.0.0.1", 0, tls) : server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }
  begin
    yield "127.0.0.1:#{address.port}"
  ensure
    server.close
  end
end

private def certificate(& : String, OpenSSL::SSL::Context::Server ->) : Nil
  dir = File.tempname("azu-cloud-tls")
  Dir.mkdir_p(dir)
  key, cert = "#{dir}/key.pem", "#{dir}/cert.pem"
  Process.run("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "1", "-subj", "/CN=localhost",
                          "-addext", "subjectAltName=IP:127.0.0.1"]).success?.should be_true
  context = OpenSSL::SSL::Context::Server.new
  context.private_key = key
  context.certificate_chain = cert
  yield cert, context
ensure
  FileUtils.rm_rf(dir) if dir
end

describe Azu::Cloud::Http do
  it "sends a body from an IO with its length, and gives the answer as it comes" do
    serve(->(context : HTTP::Server::Context) {
      request = context.request
      context.response.print "#{request.method} #{request.resource} #{request.headers["Content-Length"]?} #{request.headers["Transfer-Encoding"]?.inspect} #{request.body.try(&.gets_to_end)}"
    }) do |host|
      headers = HTTP::Headers{"Content-Length" => "5"}
      text = Azu::Cloud::Http.new.exec("PUT", URI.parse("http://#{host}/a%20b?x=1"), headers, IO::Memory.new("bytes"), &.body_io.gets_to_end)
      text.should eq("PUT /a%20b?x=1 5 nil bytes")
      headers.has_key?("Host").should be_false
    end
  end

  it "does not follow a redirect" do
    serve(->(context : HTTP::Server::Context) { context.response.redirect("http://127.0.0.1:1/") }) do |host|
      Azu::Cloud::Http.new.exec("GET", URI.parse("http://#{host}/"), &.status_code).should eq(302)
    end
  end

  it "passes on what the block raises, a file error included" do
    serve(->(context : HTTP::Server::Context) { context.response.print "x" }) do |host|
      expect_raises(ArgumentError, "mine") { Azu::Cloud::Http.new.exec("GET", URI.parse("http://#{host}/")) { raise ArgumentError.new("mine") if host.size > 0 } }
      expect_raises(File::NotFoundError) { Azu::Cloud::Http.new.exec("GET", URI.parse("http://#{host}/")) { File.open("/nonexistent/file", &.gets) } }
    end
  end

  it "asks once, also when the server hangs up without an answer" do
    asked = 0
    server = TCPServer.new("127.0.0.1", 0)
    spawn do
      while socket = server.accept?
        asked += 1
        socket.gets
        socket.close
      end
    end
    expect_raises(Azu::Cloud::Unavailable, "broke off") { Azu::Cloud::Http.new.exec("GET", URI.parse("http://127.0.0.1:#{server.local_address.port}/"), &.status_code) }
    asked.should eq(1)
  ensure
    server.try(&.close)
  end

  it "ends at the deadline although bytes keep coming" do
    serve(->(context : HTTP::Server::Context) {
      50.times do
        context.response.print "x"
        context.response.flush
        sleep 20.milliseconds
      end
    }) do |host|
      client = Azu::Cloud::Http.new(deadline: 150.milliseconds)
      expect_raises(Azu::Cloud::Unavailable, "in time") { client.exec("GET", URI.parse("http://#{host}/"), &.body_io.gets_to_end) }
    end
  end

  it "accepts a certificate it trusts, and refuses one it does not" do
    certificate do |cert, context|
      serve(->(ctx : HTTP::Server::Context) { ctx.response.print "ok" }, context) do |host|
        uri = URI.parse("https://#{host}/")
        expect_raises(Azu::Cloud::Untrusted, "certificate of 127.0.0.1") { Azu::Cloud::Http.new.exec("GET", uri, &.status_code) }
        trusting = OpenSSL::SSL::Context::Client.new
        trusting.ca_certificates = cert
        Azu::Cloud::Http.new.exec("GET", uri, tls: trusting, &.body_io.gets_to_end).should eq("ok")
      end
    end
  end
end
