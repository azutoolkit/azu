require "../spec_helper"
require "../../src/azu/flight_recorder/flight_recorder"
require "../../src/azu/testing/testing"

module FlightRecorderSpec
  struct Echo
    include Azu::Routable

    def call(context : HTTP::Server::Context)
      context.response << (context.request.body.try(&.gets_to_end) || "")
    end
  end

  struct Boom
    include Azu::Routable

    def call(context : HTTP::Server::Context)
      raise "kaput at postgres://app:hunter2@db/prod"
    end
  end

  def self.app : Azu::App
    app = Azu::App.new
    app.config.env = Azu::Environment::Test
    app.routes do
      post "/echo", Echo
      get "/boom", Boom
    end
    app
  end

  def self.client(recorder : Azu::FlightRecorder::Recorder) : Azu::Testing::Client
    handlers = [Azu::Handler::RequestId.new, Azu::FlightRecorder::Handler.new(recorder), Azu::Handler::Rescuer.new] of HTTP::Handler
    Azu::Testing::Client.new(app, handlers)
  end
end

describe Azu::FlightRecorder do
  it "records requests scrubbed of credentials, and gives the app its body back" do
    recorder = Azu::FlightRecorder::Recorder.new
    recorder.scrub << /\Anickname\z/
    client = FlightRecorderSpec.client(recorder)
    client.cookies["session"] = "s3cr3t-cookie"
    payload = {email: "ada@example.com", password: "hunter2", nickname: "countess", nested: [{api_token: "tok_123", note: "hi"}]}

    response = client.post "/echo?page=2&access_token=abc", json: payload, headers: {"Authorization" => "Bearer abc.def", "X-Request-ID" => "req-1"}
    response.body.should eq payload.to_json # the app still read the whole body

    input = recorder.inputs.first
    input.method.should eq "POST"
    input.target.should eq "/echo?page=2&access_token=[FILTERED]"
    input.request_id.should eq "req-1"
    input.status.should eq 200
    input.headers["Authorization"].should eq "[FILTERED]"
    input.headers["Cookie"].should eq "[FILTERED]"
    body = JSON.parse(input.body.not_nil!)
    body["email"].should eq "ada@example.com"
    body["password"].should eq "[FILTERED]"
    body["nickname"].should eq "[FILTERED]"
    body["nested"][0]["api_token"].should eq "[FILTERED]"
    body["nested"][0]["note"].should eq "hi"
    input.to_json.should_not contain "hunter2"
    input.to_json.should_not contain "s3cr3t-cookie"
  end

  it "does not keep a body it cannot scrub or that is too large" do
    recorder = Azu::FlightRecorder::Recorder.new
    recorder.max_body = 10
    client = FlightRecorderSpec.client(recorder)
    client.post "/echo", body: "password=hunter2", headers: {"Content-Type" => "text/plain"}
    big = client.post "/echo", json: {text: "x" * 50}
    big.body.should eq({text: "x" * 50}.to_json)
    client.post "/echo", form: {"password" => "p", "q" => "1"}

    plain, large, form = recorder.inputs
    plain.body.should be_nil
    plain.body_omitted.should eq "content type text/plain"
    large.body.should be_nil
    large.body_omitted.to_s.should contain "bytes"
    recorder.max_body = 1000
    FlightRecorderSpec.client(recorder).post "/echo", form: {"password" => "p", "q" => "1"}
    recorder.inputs.last.body.should eq "password=%5BFILTERED%5D&q=1"
    form.body.should be_nil
  end

  it "keeps the newest inputs only" do
    recorder = Azu::FlightRecorder::Recorder.new
    recorder.capacity = 3
    client = FlightRecorderSpec.client(recorder)
    5.times { |index| client.post "/echo?n=#{index}", json: {n: index} }
    recorder.inputs.map(&.target).should eq ["/echo?n=2", "/echo?n=3", "/echo?n=4"]
  end

  it "writes a replay bundle when a request ends in an unhandled exception" do
    directory = File.join(Dir.tempdir, "azu_flight_spec_#{Random::Secure.hex(4)}")
    recorder = Azu::FlightRecorder.recorder
    recorder.clear
    recorder.directory = directory
    recorder.keep = 2
    recorder.min_interval = Time::Span.zero
    begin
      clock = Azu::Clock::Fake.new(Time.utc(2026, 3, 1, 12))
      Azu::Clock.use(clock) do
        client = FlightRecorderSpec.client(recorder)
        client.post "/echo", json: {step: 1}
        clock.advance(250.milliseconds)
        client.get("/boom", headers: {"X-Request-ID" => "req-boom"}).status_code.should eq 500
      end

      files = Dir.glob(File.join(directory, "bundle-*.json"))
      files.size.should eq 1
      File.info(files.first).permissions.value.should eq 0o600
      bundle = Azu::FlightRecorder::Bundle.read(files.first)
      bundle.format.should eq "azu.replay-bundle/1"
      bundle.trigger.should eq "Exception"
      bundle.message.to_s.should contain "postgres://app:[FILTERED]@db/prod"
      bundle.request_id.should eq "req-boom"
      bundle.inputs.map { |input| {input.method, input.target, input.offset_ms} }.should eq [{"POST", "/echo", 0_i64}, {"GET", "/boom", 250_i64}]
      bundle.inputs.last.status.should eq 500

      3.times { Azu::FlightRecorder.dump("manual") }
      Dir.glob(File.join(directory, "bundle-*.json")).size.should eq 2 # `keep`
    ensure
      recorder.clear
      FileUtils.rm_rf(directory)
    end
  end

  it "writes at most one bundle per interval, and none when it is off" do
    directory = File.join(Dir.tempdir, "azu_flight_spec_#{Random::Secure.hex(4)}")
    recorder = Azu::FlightRecorder::Recorder.new
    recorder.directory = directory
    begin
      FlightRecorderSpec.client(recorder).post "/echo", json: {a: 1}
      recorder.dump("first").should_not be_nil
      recorder.dump("second").should be_nil
      recorder.dump("forced", force: true).should_not be_nil
      recorder.enabled = false
      recorder.dump("off", force: true).should be_nil
    ensure
      FileUtils.rm_rf(directory)
    end
  end
end
