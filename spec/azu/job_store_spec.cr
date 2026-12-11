require "../spec_helper"
require "../support/integration_helpers"

include IntegrationHelpers

private def raised_error : Exception
  raise "boom"
rescue ex
  ex
end

describe Azu::JobStore do
  it "keeps what an earlier record knew when a later one does not say it" do
    store = Azu::JobStore.new
    store.record("j1", "mail", "enqueued", "WelcomeJob", "req-1")
    store.record("j1", "mail", "failed", duration_ms: 4.5, error: "Boom: no")
    store.record("j1", "mail", "retrying")

    job = store.jobs.first
    job.state.should eq "retrying"
    job.job_class.should eq "WelcomeJob"
    job.request_id.should eq "req-1"
    job.duration_ms.should eq 4.5
    job.error.should eq "Boom: no"
    job.failed?.should be_false
    store.size.should eq 1
  end

  it "stays bounded: the oldest job leaves at capacity" do
    store = Azu::JobStore.new(3)
    5.times { |index| store.record("j#{index}", "mail", "enqueued") }

    store.jobs.map(&.id).should eq %w[j2 j3 j4]
    store.jobs(2).map(&.id).should eq %w[j3 j4]
    expect_raises(ArgumentError) { Azu::JobStore.new(0) }
  end

  it "forgets the error and the duration of an earlier attempt when the job runs again" do
    store = Azu::JobStore.new
    store.record("j1", "mail", "failed", "WelcomeJob", duration_ms: 4.5, error: "Boom: no")
    store.record("j1", "mail", "running")

    running = store.jobs.first
    running.error.should be_nil
    running.duration_ms.should be_nil
    running.job_class.should eq "WelcomeJob"

    store.record("j1", "mail", "failed", error: "Boom: again")
    store.record("j1", "mail", "completed", duration_ms: 2.0)
    store.jobs.first.error.should be_nil
    store.jobs.first.duration_ms.should eq 2.0
  end

  it "evicts the job that was updated longest ago, not the one first seen" do
    store = Azu::JobStore.new(2)
    store.record("a", "mail", "enqueued", "WelcomeJob", "req-1")
    store.record("b", "mail", "enqueued")
    store.record("a", "mail", "running")
    store.record("c", "mail", "enqueued")

    store.jobs.map(&.id).should eq %w[a c]
    store.for_request("req-1").map(&.id).should eq ["a"]
  end

  it "note_enqueued says who enqueued a job without moving a job that already ran back" do
    store = Azu::JobStore.new
    store.record("j1", "mail", "completed", duration_ms: 1.0)
    store.note_enqueued("j1", "mail", "WelcomeJob", "req-1")
    store.note_enqueued("j2", "mail", "WelcomeJob", nil)

    first, second = store.jobs.sort_by(&.id)
    first.state.should eq "completed"
    first.job_class.should eq "WelcomeJob"
    first.request_id.should eq "req-1"
    second.state.should eq "enqueued"
  end

  it "record_new does not touch a job it already knows" do
    store = Azu::JobStore.new
    store.record("j1", "mail", "completed", "WelcomeJob")
    store.record_new("j1", "mail", "enqueued")
    store.record_new("j2", "mail", "enqueued")

    store.jobs.map { |job| {job.id, job.state} }.should eq [{"j1", "completed"}, {"j2", "enqueued"}]
    store.counts.should eq({"completed" => 1, "enqueued" => 1})
  end

  it "lists the jobs of one request" do
    store = Azu::JobStore.new
    store.record("j1", "mail", "enqueued", request_id: "req-1")
    store.record("j2", "mail", "enqueued", request_id: "req-2")
    store.record("j3", "mail", "enqueued")

    store.for_request("req-1").map(&.id).should eq ["j1"]
  end
end

describe Azu::ExceptionPage::JobsPanel do
  it "shows the jobs the failing request enqueued, and nothing for a request without jobs" do
    store = Azu::JobStore.new
    context, _io = create_context("POST", "/orders", HTTP::Headers{"X-Request-ID" => "req-panel"})
    report = Azu::ExceptionPage::Report.build(raised_error, context)

    Azu::ExceptionPage::JobsPanel.build(report, store).should be_empty

    store.record("j1", "mail", "enqueued", "ReceiptJob", "req-panel")
    store.record("j2", "mail", "dead", "AuditJob", "req-panel", error: "Boom: no")
    store.record("j3", "mail", "enqueued", "OtherJob", "req-other")

    panel = Azu::ExceptionPage::JobsPanel.build(report, store).first
    panel.title.should eq "Jobs"
    panel.stats.map(&.value).should eq ["2", "1"]
    panel.rows.map(&.first).should eq ["ReceiptJob", "AuditJob"]
    panel.hints.first.title.should contain "enqueued 2 jobs"
  end
end
