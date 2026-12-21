require "../../spec_helper"
require "../../../src/azu/dev/dev"
require "../../../src/azu/features/features"

private def event(origin = "WelcomeMailer#welcome", delivered = true, error : String? = nil, recipients = 1) : Azu::Instrumentation::MailEvent
  Azu::Instrumentation::MailEvent.new(origin, "smtp", recipients, delivered, error, 12.milliseconds)
end

private def dashboard(mail : Azu::Dev::MailStore = Azu::Dev::MailStore.new) : String
  Azu::Components::DevDashboardComponent.new(Azu::PerformanceMetrics.new, mail: mail).render
end

private def panel(html : String, id : String) : String
  start = html.index!("id='panel-#{id}'")
  html[start...(html.index("<section id='panel-", start + 1) || html.size)]
end

private def with_flags(source : Proc(Array(Azu::Instrumentation::FeatureFlag))?, &)
  saved = Azu::Instrumentation.feature_flags
  Azu::Instrumentation.feature_flags = source
  yield
ensure
  Azu::Instrumentation.feature_flags = saved
end

private def with_runs(source : Proc(Array(Azu::Instrumentation::RunRow))?, &)
  saved = Azu::Instrumentation.runs
  Azu::Instrumentation.runs = source
  yield
ensure
  Azu::Instrumentation.runs = saved
end

describe Azu::Dev::MailStore do
  it "keeps the latest deliveries up to its capacity and counts the failed ones" do
    store = Azu::Dev::MailStore.new(2)
    store.record(event("A#a"))
    store.record(event("B#b", delivered: false, error: "IO::TimeoutError"))
    store.record(event("C#c"))

    store.deliveries.map(&.origin).should eq(["B#b", "C#c"])
    store.failed.should eq(1)
    store.clear
    store.deliveries.should be_empty
  end

  it "refuses a capacity that keeps nothing" do
    expect_raises(ArgumentError) { Azu::Dev::MailStore.new(0) }
  end
end

describe "Dev dashboard Mail tab" do
  it "is in the navigation and says when nothing was delivered" do
    html = dashboard
    html.should contain "id='tab-mail'"
    panel(html, "mail").should contain "No mail delivered"
    html.should match(/id='count-mail'[^>]*><\/span>/)
  end

  it "lists the deliveries newest first, escaped, and counts the failures next to the tab" do
    store = Azu::Dev::MailStore.new
    store.record(event("WelcomeMailer#welcome", recipients: 3))
    store.record(event("<b>Mailer</b>#reset", delivered: false, error: "Azu::Mail::DeliveryError"))

    html = dashboard(store)
    mail = panel(html, "mail")
    mail.index!("&lt;b&gt;Mailer&lt;/b&gt;#reset").should be < mail.index!("WelcomeMailer#welcome")
    mail.should_not contain "<b>Mailer</b>"
    mail.should contain "Azu::Mail::DeliveryError"
    mail.should contain "2 deliveries, 1 failed"
    html.should match(/id='count-mail'[^>]*>1<\/span>/)
  end
end

describe "Dev dashboard Features tab" do
  it "says so when the app does not load azu/features, and when no flag is defined" do
    with_flags(nil) { panel(dashboard, "features").should contain "Feature flags are not loaded" }
    with_flags(-> { [] of Azu::Instrumentation::FeatureFlag }) { panel(dashboard, "features").should contain "No feature flags defined" }
  end

  it "lists each flag with its state and what decides it" do
    flags = [
      Azu::Instrumentation::FeatureFlag.new("new_checkout", "The <one-page> checkout", false, nil, "switch", true, 2),
      Azu::Instrumentation::FeatureFlag.new("beta_search", nil, false, 10, "rollout", false, 0),
    ]
    with_flags(-> { flags }) do
      features = panel(dashboard, "features")
      features.index!("beta_search").should be < features.index!("new_checkout")
      features.should contain "1 of 2 on"
      features.should contain "10%"
      features.should contain "The &lt;one-page&gt; checkout"
      features.should_not contain "<one-page>"
    end
  end
end

describe "Azu::Features::Registry#flags" do
  it "reports what decides each flag: the environment, a switch, a rollout or the default" do
    registry = Azu::Features::Registry.new
    registry.define(:plain, default: true, description: "Plain")
    registry.define(:switched)
    registry.define(:rolled, percentage: 25)
    registry.define(:forced_by_env)
    registry.switch(:switched, true)
    registry.switch(:switched, false, 7)
    registry.switch(:rolled, true, "user-1")

    ENV["FEATURE_FORCED_BY_ENV"] = "true"
    begin
      flags = registry.flags.index_by(&.name)
      flags["plain"].source.should eq("default")
      flags["plain"].active.should be_true
      flags["plain"].description.should eq("Plain")
      flags["switched"].source.should eq("switch")
      flags["switched"].active.should be_true
      flags["switched"].scoped.should eq(1)
      flags["rolled"].source.should eq("rollout")
      flags["rolled"].percentage.should eq(25)
      flags["rolled"].active.should be_false
      flags["rolled"].scoped.should eq(1)
      flags["forced_by_env"].source.should eq("environment")
      flags["forced_by_env"].active.should be_true
    ensure
      ENV.delete("FEATURE_FORCED_BY_ENV")
    end
  end

  it "is what the dashboard reads once azu/features is loaded" do
    Azu::Instrumentation.feature_flags.should_not be_nil
  end
end

describe "Dashboard telemetry for azu dev" do
  it "exports the mail deliveries newest first, with counts, and no addresses" do
    store = Azu::Dev::MailStore.instance
    store.clear
    store.record(event("WelcomeMailer#welcome", recipients: 3), Time.utc(2026, 1, 1, 10, 0, 0))
    store.record(event("ResetMailer#reset", delivered: false, error: "Azu::Mail::DeliveryError"), Time.utc(2026, 1, 1, 10, 0, 5))
    config = Azu.current_config
    metrics = Azu::PerformanceMetrics.new
    data = JSON.parse(Azu::Dev::DashboardSnapshot.new(metrics, metrics.start_time, config.log).telemetry(config).to_json)

    mailers = data["mailers"]
    mailers["delivered"].as_i.should eq(1)
    mailers["failed"].as_i.should eq(1)
    mailers["recent"].as_a.map(&.["name"].as_s).should eq(["ResetMailer#reset", "WelcomeMailer#welcome"])
    mailers["recent"][0]["outcome"].as_s.should eq("failed")
    mailers["recent"][0]["error"].as_s.should eq("Azu::Mail::DeliveryError")
    mailers["recent"][1]["transport"].as_s.should eq("smtp")
    mailers["recent"][1]["recipients"].as_i.should eq(3)
    mailers["recent"][1]["ms"].as_f.should eq(12.0)
    data["features"]["mailers"].as_s.should eq("enabled")
  ensure
    Azu::Dev::MailStore.instance.clear
  end

  it "exports the feature flags, and says so when azu/features is not loaded" do
    config = Azu.current_config
    metrics = Azu::PerformanceMetrics.new
    snapshot = Azu::Dev::DashboardSnapshot.new(metrics, metrics.start_time, config.log)
    flags = [Azu::Instrumentation::FeatureFlag.new("new_checkout", "The new flow", false, 25, "rollout", false, 2),
             Azu::Instrumentation::FeatureFlag.new("beta", nil, true, nil, "default", true, 0)]

    with_flags(-> { flags }) do
      data = JSON.parse(snapshot.telemetry(config).to_json)
      data["flags"]["total"].as_i.should eq(2)
      data["flags"]["on"].as_i.should eq(1)
      first = data["flags"]["list"][0]
      first["name"].as_s.should eq("new_checkout")
      first["source"].as_s.should eq("rollout")
      first["percentage"].as_i.should eq(25)
      first["scoped"].as_i.should eq(2)
      data["features"]["flags"].as_s.should eq("enabled")
    end
    with_flags(nil) do
      data = JSON.parse(snapshot.telemetry(config).to_json)
      data["flags"].raw.should be_nil
      data["features"]["flags"].as_s.should eq("unavailable")
    end
  end

  it "exports the runs, how many wait for a person and how many failed, and says so when azu/runs is not loaded" do
    config = Azu.current_config
    metrics = Azu::PerformanceMetrics.new
    snapshot = Azu::Dev::DashboardSnapshot.new(metrics, metrics.start_time, config.log)
    runs = [Azu::Instrumentation::RunRow.new("run-2", "deploy", "running", "agent-1", true, "ship", nil, 2_000_i64),
            Azu::Instrumentation::RunRow.new("run-1", "deploy", "failed", "ada", false, nil, "the input is wrong", 1_000_i64)]

    with_runs(-> { runs }) do
      data = JSON.parse(snapshot.telemetry(config).to_json)
      data["runs"]["total"].as_i.should eq(2)
      data["runs"]["waiting"].as_i.should eq(1)
      data["runs"]["failed"].as_i.should eq(1)
      first = data["runs"]["list"][0]
      first["id"].as_s.should eq("run-2")
      first["actor"].as_s.should eq("agent-1")
      first["agent"].as_bool.should be_true
      first["waiting"].as_s.should eq("ship")
      data["runs"]["list"][1]["error"].as_s.should eq("the input is wrong")
      data["features"]["runs"].as_s.should eq("enabled")
    end
    with_runs(nil) do
      data = JSON.parse(snapshot.telemetry(config).to_json)
      data["runs"].raw.should be_nil
      data["features"]["runs"].as_s.should eq("unavailable")
    end
  end
end
