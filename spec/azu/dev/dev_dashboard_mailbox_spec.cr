require "../../spec_helper"
require "../../../src/azu/dev/dev"
require "../mailbox/database"

private alias Store = Azu::Dev::MailboxStore
private alias Event = Azu::Instrumentation::InboundMailEvent
private alias Row = Azu::Instrumentation::InboundMailRow

private MAIL = "From: ada@example.com\r\nTo: support@example.org\r\nSubject: Topsecret\r\n\r\nBody\r\n"

module MailboxTabSpec
  class Support < Azu::Mailbox::Base
    def process : Nil
      raise "ada@example.com is unknown" if mail.text == "Fail\n"
      bounced! if mail.text == "Bounce\n"
    end
  end
end

private def event(status = "delivered", error : String? = nil, mailbox : String? = "SupportMailbox") : Event
  Event.new("relay", mailbox, status, error, 12.milliseconds)
end

private def panel(store : Store = Store.new) : String
  html = Azu::Components::DevDashboardComponent.new(Azu::PerformanceMetrics.new, mailbox: store).render
  start = html.index!("id='panel-mailbox'")
  html[start...(html.index("<section id='panel-", start + 1) || html.size)]
end

private def telemetry : JSON::Any
  JSON.parse(Azu::Dev::DashboardSnapshot.new(Azu::PerformanceMetrics.new, Time.utc, Azu::CONFIG.log).telemetry(Azu::CONFIG).to_json)
end

private def kept(rows = [] of Row, late = 0_i64) : Azu::Instrumentation::InboundMailKept
  Azu::Instrumentation::InboundMailKept.new({"pending" => 3_i64, "failed" => 1_i64}, late, rows)
end

# With what the app would have set, and the previous after it.
private def with_mailbox(setup, kept, &)
  saved = {Azu::Instrumentation.inbound_mail_setup, Azu::Instrumentation.inbound_mail_kept}
  Azu::Instrumentation.inbound_mail_setup, Azu::Instrumentation.inbound_mail_kept = setup, kept
  yield
ensure
  saved.try { |before| Azu::Instrumentation.inbound_mail_setup, Azu::Instrumentation.inbound_mail_kept = before }
end

private def setup(routes = [{"an address", "SupportMailbox"}], queued = true)
  found = Azu::Instrumentation::InboundMailSetup.new(routes.map { |takes, mailbox| Azu::Instrumentation::InboundMailRoute.new(takes, mailbox) }, queued)
  ->(_config : Azu::Configuration) { found }
end

describe "Azu::Instrumentation.on_inbound_mail" do
  MailboxDatabase.each("reports a mail that came and how it ended, never what it says", %w[table]) do |_, _|
    Azu::Mailbox.routing { route "support@example.org", to: MailboxTabSpec::Support }
    events = [] of Event
    Azu::Instrumentation.isolate do
      Azu::Instrumentation.on_inbound_mail { |event| events << event }
      [MAIL, MAIL.sub("Body", "Bounce"), MAIL.sub("Body", "Fail")].each do |raw|
        email = Azu::Mailbox::InboundEmail.receive!(raw, "relay", "support@example.org")
        email.route rescue nil
      end
      Azu::Mailbox::InboundEmail.receive!(MAIL, "relay", "support@example.org") # there already
      Azu::Mailbox::InboundEmail.receive!(MAIL, "relay", "other@example.org").route
    end
    name = "MailboxTabSpec::Support"
    events.map { |event| {event.status, event.mailbox, event.error} }.should eq([
      {"pending", nil, nil}, {"delivered", name, nil},
      {"pending", nil, nil}, {"bounced", name, nil},
      {"pending", nil, nil}, {"failed", name, "Exception"},
      {"pending", nil, nil}, {"failed", nil, nil},
    ])
    events.to_s.should_not match(/example|Topsecret/)
  end
end

describe Azu::Dev::MailboxStore do
  it "keeps the latest events up to its capacity and counts the failed ones" do
    store = Store.new(2)
    store.record(event)
    store.record(event("failed", "Exception"))
    store.record(event("bounced"))
    store.events.map(&.status).should eq(%w[failed bounced])
    store.failed.should eq(1)
    store.clear
    store.events.should be_empty
    expect_raises(ArgumentError) { Store.new(0) }
  end

  it "asks the tables again only after something happened" do
    asked = 0
    with_mailbox(setup, -> { asked += 1; kept }) do
      store = Store.new
      3.times { store.kept }
      asked.should eq(1)
      store.record(event)
      3.times { store.kept }
      asked.should eq(2)
    end
  end

  MailboxDatabase.each("reads what the tables hold", %w[table]) do |_, _|
    Azu::Mailbox.routing { route :all, to: MailboxTabSpec::Support }
    first = Azu::Mailbox::InboundEmail.receive!(MAIL, "relay", "support@example.org")
    first.route
    second = Azu::Mailbox::InboundEmail.receive!(MAIL, "postmark", "b@example.org")
    second.created_at -= 10.minutes
    second.save!
    found = Store.new.kept || fail "nothing was read"
    found.counts.should eq({"pending" => 1, "processing" => 0, "delivered" => 1, "bounced" => 0, "failed" => 0})
    found.late.should eq(1)
    found.recent.map { |row| {row.id, row.provider, row.mailbox, row.status, row.byte_size} }.should eq([
      {second.id!, "postmark", nil, "pending", MAIL.bytesize},
      {first.id!, "relay", "MailboxTabSpec::Support", "delivered", MAIL.bytesize},
    ])
    found.to_s.should_not match(/example|Topsecret/)
  end
end

describe "Dev dashboard Mailbox tab" do
  it "says when the app does not load azu/mailbox/cql" do
    with_mailbox(nil, nil) { panel.should contain("Inbound mail is not loaded") }
  end

  it "says what is missing" do
    with_mailbox(setup([] of {String, String}, queued: false), -> { kept(late: 2_i64) }) do
      html = panel
      html.should contain("No route")
      html.should contain("azu/mailbox/joobq")
      html.should contain("2 mails wait")
    end
    with_mailbox(setup, -> { kept }) do
      panel.should_not match(/No route|azu\/mailbox\/joobq|mails wait/)
    end
  end

  it "lists the routes, the mails and what happened, escaped" do
    row = Row.new(7_i64, "relay", "<b>Box</b>", "failed", 2048_i64, Time.utc(2026, 12, 31, 10, 0, 0))
    with_mailbox(setup([{"an address", "SupportMailbox"}, {"every mail", "CatchAll"}]), -> { kept([row]) }) do
      store = Store.new
      store.record(event("pending", mailbox: nil))
      store.record(event("failed", "<i>Error</i>"))
      html = panel(store)
      html.index!("SupportMailbox").should be < html.index!("CatchAll")
      html.should contain("&lt;b&gt;Box&lt;/b&gt;")
      html.should contain("&lt;i&gt;Error&lt;/i&gt;")
      html.should contain(2048_i64.humanize_bytes)
      html.should_not match(/<b>Box|<i>Error/)
    end
  end

  it "shows the page when the tables cannot be read" do
    with_mailbox(setup, -> : Azu::Instrumentation::InboundMailKept { raise "no table" }) do
      panel.should contain("The tables cannot be read")
    end
  end

  MailboxDatabase.each("shows no address and no pattern", %w[table]) do |_, _|
    Azu::Mailbox.routing do
      route "support@example.org", to: MailboxTabSpec::Support
      route /^secretpattern/, to: MailboxTabSpec::Support
    end
    Azu::Mailbox::InboundEmail.receive!(MAIL, "relay", "support@example.org").route
    html = panel
    html.should contain("MailboxTabSpec::Support")
    html.should_not match(/ada@example|support@example|b@example|secretpattern|Topsecret/)
    data = telemetry["mailbox"].to_json
    data.should contain("MailboxTabSpec::Support")
    data.should_not match(/example\.(org|com)|secretpattern|Topsecret/)
  end
end

describe "Mailbox in azu dev's telemetry" do
  it "has the mailboxes, the counts and the events" do
    Store.instance.clear
    with_mailbox(setup([{"an address", "SupportMailbox"}, {"a pattern", "SupportMailbox"}]), -> { kept(late: 1_i64) }) do
      Store.instance.record(event("pending", mailbox: nil))
      Store.instance.record(event("failed", "Exception"))
      data = telemetry
      data["features"]["mailbox"].should eq("enabled")
      box = data["mailbox"]
      {box["routes"], box["mailboxes"], box["queued"], box["late"]}.should eq({2, ["SupportMailbox"], true, 1})
      box["counts"]["pending"].should eq(3)
      {box["events"], box["failed"]}.should eq({2, 1})
      {box["recent"][0]["status"], box["recent"][0]["error"]}.should eq({"failed", "Exception"})
    end
    with_mailbox(nil, nil) do
      data = telemetry
      {data["features"]["mailbox"], data["mailbox"]}.should eq({"unavailable", nil})
    end
  ensure
    Store.instance.clear
  end
end
