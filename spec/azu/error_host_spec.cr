require "../spec_helper"
require "../support/integration_helpers"
require "../../src/azu/contract"

include IntegrationHelpers

private class LeakyError < Exception
end

private def failing(host : String?, accept : String, error : Exception = LeakyError.new("password is hunter2")) : {HTTP::Server::Context, String}
  headers = HTTP::Headers{"Accept" => accept, "X-Marker" => "marker-value"}
  headers["Host"] = host if host
  context, io = create_context("GET", "/orders?note=param-value", headers)
  rescuer = Azu::Handler::Rescuer.new(Log.for("spec.error_host"))
  rescuer.next = ->(_context : HTTP::Server::Context) { raise error }
  rescuer.call(context)
  context.response.close
  io.rewind
  {context, HTTP::Client::Response.from_io(io).body}
end

# `Spark::Connection#detail` is private, and the WebSocket client of the specs always sends its own Host
private class SparkDetail < Azu::Spark::Connection
  def shown(@context : HTTP::Server::Context, message : String) : String
    detail("internal", message)
  end
end

# What only a developer may read: the message and class of the exception, where it was raised, the request's headers
private SECRETS = ["hunter2", "LeakyError", "error_host_spec.cr", "marker-value"]

# A site can point its own domain name at a developer's machine (DNS rebinding) and read what the app answers it.
describe "Development error details and the Host" do
  around_each { |example| with_azu_env(Azu::Environment::Development) { example.run } }

  formats = ["text/html", "application/json", "application/problem+json", "application/xml", "text/plain", "*/*", "image/png"]

  it "answers a domain name that could be anyone's as production does" do
    formats.each do |accept|
      ["evil.test:4000", "localhost.evil.test", "127.0.0.1.evil.test", "localhost, evil.test", ""].each do |host|
        context, body = failing(host, accept)
        context.response.status_code.should eq 500
        SECRETS.each { |secret| {accept, host, secret, body.includes?(secret)}.should eq({accept, host, secret, false}) }
      end
    end
  end

  it "says there where the details are" do
    JSON.parse(failing("myapp.test:4000", "application/json")[1])["detail"].as_s.should contain "localhost"
    failing("myapp.test:4000", "text/html")[1].should contain "localhost"
  end

  it "shows everything at localhost, an IP address and without a Host" do
    ["localhost:4000", "app.localhost", "127.0.0.1:4000", "192.168.1.5:4000", "[::1]:4000", nil].each do |host|
      failing(host, "text/html")[1].should contain "hunter2"
      body = JSON.parse(failing(host, "application/json")[1])
      body["title"].should eq "password is hunter2"
      body["exception"]["class"].should eq "LeakyError"
    end
  end

  it "holds in the legacy and envelope formats" do
    config = Azu::CONFIG
    before = config.error_format
    [Azu::ErrorFormat::Legacy, Azu::ErrorFormat::Envelope].each do |format|
      config.error_format = format
      body = failing("evil.test", "application/json")[1]
      SECRETS.each { |secret| body.should_not contain secret }
    end
  ensure
    config.error_format = before if config && before
  end

  it "keeps what an error says to clients, without its context and backtrace" do
    error = Azu::Response::NotFound.new("/orders")
    body = JSON.parse(failing("evil.test", "application/json", error)[1])
    body["title"].should eq error.title
    body["detail"].should eq error.detail
    body["exception"]?.should be_nil
    body["backtrace"]?.should be_nil
    body["context"]?.should be_nil
  end

  it "leaves the counterexample of a broken contract out" do
    violation = -> { Azu::Contract::Violation.new("Cart#add", {"card" => "4111"}) }
    config = Azu::CONFIG
    before = config.error_format
    config.error_format = Azu::ErrorFormat::Envelope
    failing("evil.test", "application/json", violation.call)[1].should_not contain "4111"
    failing("localhost", "application/json", violation.call)[1].should contain "4111"
  ensure
    config.error_format = before if config && before
  end

  it "gives an app's own renderer nothing more" do
    seen = [] of String
    config = Azu::CONFIG
    before = config.error_renderer
    config.error_renderer = ->(_context : HTTP::Server::Context, error : Azu::Response::Error) { seen << "#{error.title} #{error.detail} #{error.fingerprint} #{error.context.try(&.environment).inspect}"; nil }
    failing("evil.test", "application/json")
    seen.first.should_not contain "hunter2"
    seen.first.should end_with "nil"
  ensure
    config.error_renderer = before if config
  end

  it "still reports the whole error on the server" do
    Azu::Instrumentation.isolate do
      reports = [] of String
      Azu::Instrumentation.on_exception { |report| reports << report.message }
      failing("evil.test", "application/json")
      reports.should eq ["password is hunter2"]
    end
  end

  it "sends a fingerprint that does not depend on the message" do
    fingerprints = ["one", "two"].map { |message| failing("evil.test", "text/html", LeakyError.new(message))[0].response.headers["X-Error-Fingerprint"] }
    fingerprints.uniq.size.should eq 1
  end

  it "says nothing about details on a page that lost none" do
    failing("evil.test", "text/html", Azu::Response::NotFound.new("/orders"))[1].should_not contain "Open the app at localhost"
  end

  it "changes nothing outside development" do
    [Azu::Environment::Production, Azu::Environment::Test].each do |env|
      with_azu_env(env) do
        ["evil.test", "localhost"].each do |host|
          failing(host, "text/html")[1].should_not contain "Open the app at localhost"
          JSON.parse(failing(host, "application/json")[1])["detail"].as_s.should eq "Internal Server Error"
        end
      end
    end
  end

  it "holds for the error frames of Spark" do
    shown = ->(host : String) do
      context, _ = create_context("GET", "/spark", HTTP::Headers{"Host" => host})
      SparkDetail.new(HTTP::WebSocket.new(IO::Memory.new)).shown(context, "password is hunter2")
    end
    shown.call("evil.test:4000").should eq "internal"
    shown.call("localhost:4000").should eq "password is hunter2"
  end
end
