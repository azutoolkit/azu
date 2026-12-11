require "../../spec_helper"
require "../../../src/azu/dev/dev"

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
end
