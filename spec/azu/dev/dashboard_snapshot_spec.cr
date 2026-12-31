require "../../spec_helper"
require "../../../src/azu/dev/dev"

describe Azu::Dev::DashboardSnapshot do
  it "shares browser calculations and exports bounded, redacted data" do
    metrics = Azu::PerformanceMetrics.new
    [0.15, 2.0, 4.0, 16.7].each_with_index do |ms, i|
      metrics.record_request("Posts::Index", "GET", "/posts?password=secret-value", ms, 0_i64, 0_i64, i == 3 ? 422 : 200)
    end
    metrics.record_cache("private-cache-key", "get", "memory", 1.0, true, 17)
    config = Azu.current_config
    browser = Azu::Components::DashboardDataProvider.new(metrics, metrics.start_time, config.log)
    shared = Azu::Dev::DashboardSnapshot.new(metrics, metrics.start_time, config.log)
    data = JSON.parse(shared.telemetry(config).to_json)
    data["health"]["score"].as_i.should eq browser.health_score
    data["requests"]["p99_ms"].as_f.should eq browser.latency.not_nil!.p99
    data["requests"]["error_rate"].as_f.should eq browser.stats.error_rate
    data["series"]["traffic"].as_a.map(&.as_f).should eq browser.traffic_series
    data["cache"]["hit_rate"].as_f.should eq browser.cache_stats.hit_rate
    data["routes"]["total"].as_i.should eq browser.routes.size
    data.to_json.should_not contain "secret-value"
    data.to_json.should_not contain "private-cache-key"
    data["series"].as_h.each_value { |series| series.as_a.size.should be <= 120 }
  end

  it "can be written as JSON when the mounts of the components it knows have been forgotten" do
    metrics = Azu::PerformanceMetrics.new
    metrics.record_component("counter-1", "Counter", "refresh", 1.0, 0_i64, 0_i64)
    config = Azu.current_config

    data = JSON.parse(Azu::Dev::DashboardSnapshot.new(metrics, metrics.start_time, config.log).telemetry(config).to_json)

    data["components"]["avg_age"].as_f.should eq 0.0
  end

  it "exports the handler pipeline in order, with a note for Azu's own handlers" do
    config = Azu::Configuration.new
    config.handlers = [Azu::Handler::RequestId.new, Azu::Handler::Rescuer.new] of HTTP::Handler
    metrics = Azu::PerformanceMetrics.new

    Azu.with_config(config) do
      data = JSON.parse(Azu::Dev::DashboardSnapshot.new(metrics, metrics.start_time, config.log).telemetry(config).to_json)
      handlers = data["pipeline"]["handlers"].as_a

      handlers.map(&.["name"].as_s).should eq ["Azu::Handler::RequestId", "Azu::Handler::Rescuer"]
      handlers[1]["note"].as_s.should eq "Turns an exception raised below into an error response"
    end
  end

  it "has a pipeline note only for handler classes that exist" do
    known = [Azu::Handler::RequestId, Azu::Handler::Logger, Azu::Handler::SimpleLogger, Azu::Handler::Rescuer,
             Azu::Handler::SecurityHeaders, Azu::Handler::Static, Azu::Handler::CORS, Azu::Handler::CSRF,
             Azu::Handler::Throttle, Azu::Handler::Compression, Azu::Handler::Authentication,
             Azu::Handler::HealthCheck, Azu::Handler::Locale, Azu::Handler::IpSpoofing,
             Azu::Handler::DevDashboard, Azu::Handler::PerformanceMonitor].map(&.name)
    (Azu::Dev::DashboardSnapshot::PIPELINE_NOTES.keys - known).should eq ["Azu::Inertia::Handler"]
  end

  it "does not turn missing cache reads or cookie sessions into zero" do
    config = Azu.current_config
    before = config.env
    config.env = Azu::Environment::Development
    Azu::Dev::IntegrationEvents.sessions("cookie", 42_i64)
    Azu::Dev::IntegrationEvents.session("sign-in", "accepted")
    Azu::Dev::IntegrationEvents.mailer("WelcomeMailer", "Static preview")
    Azu::Dev::IntegrationEvents.delivery("WelcomeMailer", "delivered")
    metrics = Azu::PerformanceMetrics.new
    data = JSON.parse(Azu::Dev::DashboardSnapshot.new(metrics, metrics.start_time, config.log).telemetry(config).to_json)
    data["cache"]["hit_rate"].raw.should be_nil
    data["sessions"]["active"].raw.should be_nil
    data["sessions"]["recent"][0]["outcome"].as_s.should eq "accepted"
    data["mailers"]["registered"][0]["preview"].as_s.should eq "Static preview"
  ensure
    config.env = before if config && before
    Azu::Dev::IntegrationEvents.reset
  end

  it "bounds optional event stores and rejects unknown outcomes" do
    config = Azu.current_config
    before = config.env
    config.env = Azu::Environment::Development
    150.times { Azu::Dev::IntegrationEvents.session("sign-in", "accepted") }
    Azu::Dev::IntegrationEvents.session("password", "secret")
    JSON.parse(Azu::Dev::IntegrationEvents.snapshot.to_json)["sessions"]["recent"].as_a.size.should eq 100
    config.env = Azu::Environment::Production
    Azu::Dev::IntegrationEvents.reset
    Azu::Dev::IntegrationEvents.delivery("WelcomeMailer", "delivered")
    JSON.parse(Azu::Dev::IntegrationEvents.snapshot.to_json)["mailers"]["recent"].as_a.should be_empty
  ensure
    config.env = before if config && before
    Azu::Dev::IntegrationEvents.reset
  end
end

describe "the llm section of the telemetry" do
  it "counts model calls and the tokens paid for, by digest and never by prompt" do
    config = Azu.current_config
    before = config.env
    config.env = Azu::Environment::Development
    Azu::Dev::LLMStore.instance.clear
    Azu::LLM.call(model: "fake-1", prompt: "the private prompt") { |call| call.tokens(7, 2); "the private answer" }
    Azu::Dev::LLMStore.instance.record(Azu::Instrumentation::LLMEvent.new(
      model: "fake-1", prompt_sha256: "ab", tokens_in: 7_i64, tokens_out: 2_i64, duration: 1.millisecond,
      outcome: "replayed", error: nil, request_id: nil, run_id: "r1", step: "ask"))
    metrics = Azu::PerformanceMetrics.new
    data = JSON.parse(Azu::Dev::DashboardSnapshot.new(metrics, metrics.start_time, config.log).telemetry(config).to_json)
    llm = data["llm"]

    llm["calls"].as_i.should eq 2
    llm["replayed"].as_i.should eq 1
    llm["tokens_in"].as_i.should eq 7
    llm["tokens_out"].as_i.should eq 2
    llm["recent"][0]["run"].as_s.should eq "r1"
    llm["recent"][1]["prompt_sha256"].as_s.should eq Digest::SHA256.hexdigest("the private prompt")
    data["features"]["llm"].as_s.should eq "enabled"
    data.to_json.should_not contain "private"
  ensure
    config.env = before if config && before
    Azu::Dev::LLMStore.instance.clear
  end
end
