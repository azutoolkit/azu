require "../../spec_helper"
require "../../../src/azu/dev/dev"

private alias Monitor = Azu::Handler::PerformanceMonitor
private alias State = Azu::Dev::DashboardSnapshot::Monitoring

private def metrics_with(statuses : Array(Int32)) : Azu::PerformanceMetrics
  Azu::PerformanceMetrics.new.tap do |metrics|
    statuses.each { |status| metrics.record_request("Users::Index", "GET", "/users", 5.0, 0_i64, 0_i64, status) }
  end
end

private def snapshot(metrics : Azu::PerformanceMetrics, errors = Azu::ErrorStore.new) : Azu::Components::DashboardDataProvider
  Azu::Components::DashboardDataProvider.new(metrics, Time.utc, Log.for("spec"), errors)
end

private def page(metrics : Azu::PerformanceMetrics, errors = Azu::ErrorStore.new) : String
  Azu::Components::DevDashboardComponent.new(metrics, errors: errors).render
end

private def with_app(enabled : Bool, handlers = [] of HTTP::Handler, &)
  config = Azu::Configuration.new
  config.performance_enabled = enabled
  config.handlers = handlers
  Azu.with_config(config) { yield }
end

private def failed_store : Azu::ErrorStore
  Azu::ErrorStore.new.tap(&.record(Azu::ExceptionPage::Report.build(Exception.new("boom"))))
end

describe "Setup of the development dashboard" do
  it "says that monitoring is off, and how to turn it on" do
    with_app(enabled: false) do
      metrics = Azu::PerformanceMetrics.new
      snapshot(metrics).monitoring.should eq State::Off
      page(metrics).should contain "PERFORMANCE_MONITORING=true crystal run"
    end
  end

  it "says that the monitor is not in the handler chain" do
    with_app(enabled: true) do
      metrics = Azu::PerformanceMetrics.new
      snapshot(metrics).monitoring.should eq State::NotMounted
      html = page(metrics)
      html.should contain "the monitor is not in the handler chain"
      html.should_not contain "PERFORMANCE_MONITORING=true crystal run"
    end
  end

  it "tells a monitor of its own metrics from the one that is read" do
    metrics = Azu::PerformanceMetrics.new
    with_app(enabled: true, handlers: [Monitor.new] of HTTP::Handler) do
      snapshot(metrics).monitoring.should eq State::OtherMonitor
      page(metrics).should contain "DevDashboard.new(metrics: monitor.metrics)"
    end
    with_app(enabled: false, handlers: [Monitor.new(metrics)] of HTTP::Handler) do
      snapshot(metrics).monitoring.should eq State::Recording
      page(metrics).should_not contain "Requests are not recorded"
    end
  end

  it "asks for no setup once a request was recorded, whatever the chain looks like" do
    with_app(enabled: false) { page(metrics_with([200])).should_not contain "Requests are not recorded" }
  end

  it "gives no score and no all-clear before the first request" do
    empty = page(Azu::PerformanceMetrics.new)
    empty.should contain "Health score not available"
    empty.should contain "Nothing measured yet"
    empty.should_not contain "All systems nominal"
    empty.should_not contain "requests all succeeded"

    busy = page(metrics_with([200]))
    busy.should contain "out of 100"
    busy.should_not contain "Nothing measured yet"
  end

  it "shows the kept errors when nothing else counts them" do
    errors = failed_store
    insight = snapshot(Azu::PerformanceMetrics.new, errors).insights.first
    insight.tab.should eq "errors"
    page(Azu::PerformanceMetrics.new, errors).should contain "Server errors since boot"

    snapshot(metrics_with([500]), errors).insights.map(&.message).should_not contain "Server errors since boot"
  end

  it "tells azu dev whether the score means anything" do
    config = Azu.current_config
    {Azu::PerformanceMetrics.new => false, metrics_with([200]) => true}.each do |metrics, measured|
      health = JSON.parse(snapshot(metrics).telemetry(config).to_json)["health"]
      health["measured"].should eq measured
      health["score"].as_i?.should_not be_nil
    end
  end
end
