require "../../spec_helper"
require "../../../src/azu/dev/dev"
require "../../support/integration_helpers"

include IntegrationHelpers

private alias Observation = Azu::Dev::Observation

# In everything a person or a program could send, and searched for in everything that is kept and shown.
private SECRET = "s3cr3tMARKER"

private class Refused < Exception
end

private def observed(sessions : Int32 = 1, &)
  config = Azu::Configuration.new
  config.env = Azu::Environment::Production
  config.database.instrument = false # as in production; the specs' own environment has it on
  monitor = Azu::Handler::PerformanceMonitor.new
  config.performance_monitor = monitor
  Azu.with_config(config) do
    Observation.enable
    sessions.times { Observation.watch }
    begin
      yield monitor, config
    ensure
      Observation.disable
    end
  end
end

private def serve(monitor : Azu::Handler::PerformanceMonitor, target : String, &answer : HTTP::Server::Context ->) : Nil
  rescuer = Azu::Handler::Rescuer.new
  rescuer.next = answer
  monitor.next = rescuer
  request = HTTP::Request.new("GET", target, HTTP::Headers{"Authorization" => "Bearer #{SECRET}", "Cookie" => "sid=#{SECRET}", "X-Request-ID" => "request-1"})
  response = HTTP::Server::Response.new(IO::Memory.new)
  context = HTTP::Server::Context.new(request, response)
  Azu::RequestContext.scope(context, "request-1") { monitor.call(context) }
end

# What a session leaves in each store.
private def busy(monitor : Azu::Handler::PerformanceMonitor) : Nil
  serve(monitor, "/users/#{SECRET}1?token=#{SECRET}") do
    Azu::QueryStore.instance.record_query("SELECT * FROM users WHERE name = '#{SECRET}' /* #{SECRET} */", [SECRET], 3.0, 1_i64, "bad '#{SECRET}'",
      nil, nil, "request-1", nil, "GET", "/users/#{SECRET}1", 0_u64, context: SECRET, params_shown: true)
    Azu::Instrumentation.cache("user:#{SECRET}1", "get", "memory") { nil }
    Azu::Instrumentation.report_mail(Azu::Instrumentation::MailEvent.new("UserMailer#welcome", "smtp", 1, false, "550 no such user <#{SECRET}@example.com>", 1.millisecond))
    Azu::JobStore.instance.record("1", "default", "failed", "SendJob", "request-1", 1.0, "password: #{SECRET}")
    raise Refused.new("token=#{SECRET} of #{SECRET}@example.com refused", cause: Exception.new("Key (name)=(#{SECRET}) exists"))
  end
end

private def page(monitor : Azu::Handler::PerformanceMonitor) : String
  view = Azu::Dev::RemoteView.new("ledger", "production", "web-1", "Ada", Time.utc + 30.minutes)
  Azu::Components::DevDashboardComponent.new(monitor.metrics, remote: view).render
end

describe Azu::Dev::Observation do
  it "is off: outside development nothing is kept" do
    config = Azu::Configuration.new
    config.env = Azu::Environment::Production
    config.performance_monitor = monitor = Azu::Handler::PerformanceMonitor.new
    Azu.with_config(config) do
      Azu::Dev.observing?.should be_false
      Azu::Dev.keeping_errors?.should be_false
      Azu::Dev.monitoring?.should be_false
      expect_raises(ArgumentError) { Observation.watch }

      before = Azu::ErrorStore.instance.size
      busy(monitor)
      Azu::ErrorStore.instance.size.should eq before
      Azu::Dev::TraceStore.instance.traces.should be_empty
      Azu::Dev::MailStore.instance.deliveries.should be_empty
    end
  ensure
    {Azu::QueryStore, Azu::JobStore}.each(&.instance.clear)
  end

  it "keeps errors all the time, and requests only while somebody watches" do
    observed(sessions: 0) do |monitor|
      busy(monitor)
      Azu::ErrorStore.instance.groups.map(&.exception_class).should contain "Refused"
      Azu::Dev::TraceStore.instance.traces.should be_empty

      Observation.watch
      busy(monitor)
      Azu::Dev::TraceStore.instance.traces.size.should eq 1
    end
  ensure
    Azu::JobStore.instance.clear
  end

  it "forgets what it collected when the last one leaves, and keeps the errors" do
    observed(sessions: 2) do |monitor|
      busy(monitor)
      Observation.unwatch
      Azu::Dev::TraceStore.instance.traces.should_not be_empty

      Observation.unwatch
      Observation.watching?.should be_false
      Azu::Dev::TraceStore.instance.traces.should be_empty
      Azu::QueryStore.instance.queries.should be_empty
      Azu::QueryStore.instance.collecting?.should be_false
      monitor.metrics.recent_requests(10).should be_empty
      Azu::ErrorStore.instance.groups.should_not be_empty
      Observation.unwatch # one too many changes nothing
      Observation.watching?.should be_false
    end
  ensure
    Azu::JobStore.instance.clear
  end

  it "keeps no value a person or a program sent, in any store or on any page" do
    enabled = Azu::QueryStore.instance.enabled?
    observed do |monitor|
      Azu::QueryStore.instance.enabled = true # as azu/cql does
      busy(monitor)
      kept = [
        page(monitor), monitor.metrics.recent_requests(10).to_json, monitor.metrics.recent_caches(10).map(&.key).to_json,
        Azu::Dev::TraceStore.instance.traces.to_json, Azu::QueryStore.instance.queries.to_json, Azu::JobStore.instance.jobs.to_json,
        Azu::Dev::MailStore.instance.deliveries.map(&.error).to_json,
      ]
      Azu::ErrorStore.instance.recent.each { |report| kept << report.to_json << report.to_markdown << Azu::ExceptionPage.new(report).render }

      # What helps is there, so the search below means something.
      page = kept.first
      {"SELECT * FROM users WHERE name = ?", "/users/[value]", "user:[value]", "UserMailer#welcome", "SendJob", "Refused"}.each { |shown| {shown, page.includes?(HTML.escape(shown))}.should eq({shown, true}) }
      kept.each { |text| text.scan(/.{0,60}#{SECRET}.{0,20}/).map(&.[0]).should be_empty }
    end
  ensure
    Azu::QueryStore.instance.enabled = enabled == true
    Azu::JobStore.instance.clear
  end

  it "stores as it always did in development" do
    config = Azu::Configuration.new
    config.env = Azu::Environment::Development
    config.performance_monitor = monitor = Azu::Handler::PerformanceMonitor.new
    Azu.with_config(config) do
      Observation.enable
      Azu::Dev.redacting?.should be_false
      serve(monitor, "/find?q=ada", &.response.print("ok"))
      monitor.metrics.recent_requests(1).first.path.should eq "/find?q=ada"
    ensure
      Observation.disable
    end
  ensure
    Azu::Dev::TraceStore.instance.clear
  end
end

describe Azu::Dev::RemoteView do
  it "draws no tool, and says whose system it is" do
    observed do |monitor|
      html = page(monitor)
      html.should match(/id='azd-remote'.*PRODUCTION.*ledger, instance web-1.*Read-only for Ada.*Ends in 30 min/m)
      {"tab-cql", "tab-rest", "azd-setting", "azd-flag", "azd-sql", "azd-cql", "azd-mailbox-try"}.each { |id| html.should_not contain "id='#{id}'" }
      {"clear", "sql-run", "sql-open", "browse-table", "task-run", "flag-new", "flag-switch", "setting-show", "setting-edit",
       "rest-try", "mailbox-run", "panel-run"}.each { |action| html.should_not contain "data-action='#{action}'" }
      html.should_not contain "azdCQL = "
    end
  end

  it "shows an added panel only when it was declared for it" do
    before = Azu::Dev::Panels.instance
    Azu::Dev::Panels.instance = Azu::Dev::Panels.new
    Azu::Dev.panel("here", "Here") { PlainPanel.new }
    Azu::Dev.panel("anywhere", "Anywhere", remote: true) { PlainPanel.new }
    observed do |monitor|
      html = page(monitor)
      html.should contain "id='tab-anywhere'"
      html.should_not contain "id='tab-here'"
    end
  ensure
    Azu::Dev::Panels.instance = before if before
  end
end

private class PlainPanel < Azu::Dev::Panel
  def content : Nil
    paragraph "plain"
  end
end
