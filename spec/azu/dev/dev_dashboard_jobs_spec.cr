require "../../spec_helper"
require "../../../src/azu/dev/dev"
require "../../support/integration_helpers"

include IntegrationHelpers

private def get(handler : HTTP::Handler, path : String) : HTTP::Client::Response
  context, io = create_context("GET", path, HTTP::Headers{"Accept" => "text/html"})
  handler.call(context)
  context.response.close
  io.rewind
  HTTP::Client::Response.from_io(io)
end

private def dashboard(store : Azu::JobStore) : String
  Azu::Components::DevDashboardComponent.new(Azu::PerformanceMetrics.new, jobs: store).render
end

private def jobs_panel(html : String) : String
  start = html.index!("id='panel-jobs'")
  html[start...(html.index("<section id='panel-", start + 1) || html.size)]
end

describe "Dev dashboard Jobs tab" do
  it "is in the navigation and says when no job was recorded" do
    html = dashboard(Azu::JobStore.new)

    html.should contain "id='tab-jobs'"
    panel = jobs_panel(html)
    panel.should contain "No background jobs recorded"
    panel.should contain "azu/joobq"
  end

  it "lists the recent jobs, newest first, with their state, request and error" do
    store = Azu::JobStore.new
    store.record("jid-1", "mail", "enqueued", "WelcomeMailJob", "req-1")
    store.record("jid-2", "mail", "completed", "ReceiptJob", "req-2", duration_ms: 12.5)
    store.record("jid-3", "billing", "dead", "ChargeJob", "req-3", duration_ms: 3.0, error: "PaymentError: <declined>")

    panel = jobs_panel(dashboard(store))

    panel.index!("ChargeJob").should be < panel.index!("ReceiptJob")
    panel.index!("ReceiptJob").should be < panel.index!("WelcomeMailJob")
    panel.should contain "req-3"
    panel.should contain "billing"
    panel.should contain "PaymentError: &lt;declined&gt;"
    panel.should_not contain "<declined>"
    panel.should contain "3 jobs"
  end

  it "counts the failed and dead jobs next to the tab" do
    store = Azu::JobStore.new
    dashboard(store).should match(/id='count-jobs'[^>]*><\/span>/)

    store.record("jid-1", "mail", "failed", "WelcomeMailJob")
    store.record("jid-2", "mail", "dead", "ReceiptJob")
    store.record("jid-3", "mail", "completed", "ReceiptJob")
    dashboard(store).should match(/id='count-jobs'[^>]*>2<\/span>/)
  end

  it "says how many of the kept jobs the table shows, and counts failures over all of them" do
    store = Azu::JobStore.new
    150.times { |index| store.record("f#{index}", "mail", "failed", "ChargeJob") }
    150.times { |index| store.record("c#{index}", "mail", "completed", "ReceiptJob") }

    html = dashboard(store)
    panel = jobs_panel(html)
    panel.should contain "the last 100 of 300 jobs"
    panel.scan("<tr data-filter").size.should eq 100
    html.should match(/id='count-jobs'[^>]*>150<\/span>/)
  end

  it "puts a title on the error cell only when there is an error" do
    store = Azu::JobStore.new
    store.record("jid-1", "mail", "completed", "ReceiptJob")
    jobs_panel(dashboard(store)).should_not match(/ title[ >]/)
  end

  it "is served by the handler from its store, and emptied by ?clear=true" do
    with_azu_env(Azu::Environment::Development) do
      store = Azu::JobStore.new
      store.record("jid-1", "mail", "dead", "ChargeJob")
      handler = Azu::Handler::DevDashboard.new(metrics: Azu::PerformanceMetrics.new, jobs: store)

      jobs_panel(get(handler, "/dev-dashboard").body).should contain "ChargeJob"

      get(handler, "/dev-dashboard?clear=true").status_code.should eq 302
      store.size.should eq 0
    end
  end
end
