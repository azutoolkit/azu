require "../../spec_helper"
require "../../../src/azu/dev/dev"
require "../../../src/azu/mail/testing"
require "../mailbox/database"
require "log/spec"

private LOCAL = {"X-Requested-With" => "azu-dashboard", "Host" => "localhost:4000"}
private PAGE  = {"Host" => "localhost:4000"}

private EVIL = <<-MAIL.gsub('\n', "\r\n")
  From: "<script>alert(1)</script>" <eve@example.com>
  To: support@example.org
  Subject: <img src=x onerror=alert(2)>
  MIME-Version: 1.0
  Content-Type: multipart/mixed; boundary=b

  --b
  Content-Type: text/html

  <script>alert(3)</script><img src="https://evil.test/seen.gif"><img src="cid:logo">
  --b
  Content-Type: image/png
  Content-ID: <logo>
  Content-Transfer-Encoding: base64

  iVBORw==
  --b
  Content-Type: text/plain; name="<b>file.txt"
  Content-Disposition: attachment; filename="<b>file.txt"

  Notes
  --b--
  MAIL

module ConductorSpec
  class_property seen = [] of String

  class Support < Azu::Mailbox::Base
    def process : Nil
      ConductorSpec.seen << "#{mail.subject} for #{inbound_email.recipient}"
      raise ArgumentError.new("#{mail.from} is unknown") if mail.subject == "Fail"
      bounced! if mail.subject == "Bounce"
    end
  end
end

private def ask(path : String, body = nil, method : String = body ? "POST" : "GET", headers : Hash(String, String) = body ? LOCAL : PAGE,
                remote : String = "127.0.0.1") : HTTP::Client::Response
  sent = HTTP::Headers.new
  headers.each { |name, value| sent[name] = value }
  io = IO::Memory.new
  request = HTTP::Request.new(method, "/dev-dashboard/mailbox/#{path}", sent, body.is_a?(String) ? body : body.try(&.to_json))
  request.remote_address = Socket::IPAddress.new(remote, 0)
  context = HTTP::Server::Context.new(request, HTTP::Server::Response.new(io))
  handler = Azu::Handler::DevDashboard.new
  handler.next = ->(passed : HTTP::Server::Context) { passed.response.status_code = 418 }
  handler.call(context)
  context.response.close
  HTTP::Client::Response.from_io(io.rewind)
end

private def draft(subject = "Hello", from = "Ada <ada@example.com>", to = "support@example.org", text = "Hi")
  {from: from, to: to, subject: subject, text: text}
end

private def answer(response : HTTP::Client::Response, status = 200) : JSON::Any
  response.status_code.should eq(status), response.body
  JSON.parse(response.body)
end

private def newest : Azu::Mailbox::InboundEmail
  Azu::Mailbox::InboundEmail.order_by(id: :desc).first || fail "no mail"
end

describe "Dev dashboard: inbound mail by hand" do
  around_each do |example|
    ConductorSpec.seen.clear
    with_azu_env(Azu::Environment::Development) { example.run }
  end

  MailboxDatabase.each("receives a written mail and processes it at once", %w[table]) do |_, _|
    Azu::Mailbox.routing { route "support@example.org", to: ConductorSpec::Support }
    result = answer(ask("receive", draft))
    ConductorSpec.seen.should eq(["Hello for support@example.org"])
    {newest.status, newest.provider}.should eq({Azu::Mailbox::Status::Delivered, "dashboard"})
    result["message"].should eq("Mail #{newest.id}: delivered by ConductorSpec::Support")
    {result["error"], result["page"]}.should eq({nil, "/dev-dashboard/mailbox/mail?id=#{newest.id}"})
    answer(ask("receive", draft("Bounce")))["message"].as_s.should contain("bounced by")
    answer(ask("receive", draft(to: "other@example.org")))["message"].as_s.should contain("no route takes it")
  end

  MailboxDatabase.each("shows what the mailbox raised, and logs its class only", %w[table]) do |_, _|
    Azu::Mailbox.routing { route :all, to: ConductorSpec::Support }
    logged = String.build do |io|
      Log.capture do |logs|
        answer(ask("receive", draft("Fail")))["error"].as_s.should match(/ArgumentError: .*ada@example.com.* is unknown/)
        logs.@entries.each { |entry| io << entry.message << entry.exception.try(&.message) }
      end
    end
    logged.should contain("ArgumentError")
    logged.should_not contain("ada@example.com")
    newest.status.should eq(Azu::Mailbox::Status::Failed)
  end

  MailboxDatabase.each("receives a pasted message, once", %w[table]) do |_, _|
    Azu::Mailbox.routing { route "list@example.org", to: ConductorSpec::Support }
    raw = "Subject: Pasted\n\nBody\n"
    answer(ask("receive", {raw: raw, to: "list@example.org"}))["error"].should eq(nil)
    ConductorSpec.seen.should eq(["Pasted for list@example.org"])
    answer(ask("receive", {raw: raw, to: "list@example.org"}))["message"].as_s.should contain("kept before")
    ConductorSpec.seen.size.should eq(1)
    Azu::Mailbox::InboundEmail.count.should eq(1)
  end

  MailboxDatabase.each("says why a mail cannot be", %w[table]) do |_, _|
    answer(ask("receive", draft(from: "nobody")), 422)["error"].as_s.should_not be_empty
    answer(ask("receive", draft(subject: "a\r\nBcc: x@example.com")), 422)["error"].as_s.should contain("line break")
    answer(ask("receive", {raw: "a" * 1_000_001}), 413)
    answer(ask("receive", "[]"), 400)
    answer(ask("receive", method: "GET", headers: LOCAL), 405)
    Azu::Mailbox::InboundEmail.count.should eq(0)
  end

  MailboxDatabase.each("runs a finished mail again, and never one somebody is at", %w[table]) do |_, _|
    Azu::Mailbox.routing { route :all, to: ConductorSpec::Support }
    ["Hello", "Bounce", "Fail"].each do |subject|
      ConductorSpec.seen.clear
      id = answer(ask("receive", draft(subject)))["id"]
      answer(ask("again", {id: id}))["id"].should eq(id)
      answer(ask("again", {id: id.to_s}))["id"].should eq(id)
      ConductorSpec.seen.size.should eq(3)
    end
    email = newest
    email.status = Azu::Mailbox::Status::Processing
    email.save!
    answer(ask("again", {id: email.id}))["message"].as_s.should contain("somebody else")
    ConductorSpec.seen.size.should eq(3)
    answer(ask("again", {id: 0}), 404)
    answer(ask("again", {id: "x"}), 404)
    # `route`, which jobs call, still leaves a finished mail alone
    email.status = Azu::Mailbox::Status::Delivered
    email.save!
    email.route.should be_false
  end

  MailboxDatabase.each("opens a mail; nothing in it runs or loads anything", %w[table]) do |_, _|
    email = Azu::Mailbox::InboundEmail.receive!(EVIL, "relay", "hidden@example.org")
    page = ask("mail?id=#{email.id}")
    page.status_code.should eq(200)
    page.headers["Cache-Control"].should eq("no-store")
    page.body.should contain("&lt;img src=x onerror=alert(2)&gt;")
    page.body.should contain("&lt;b&gt;file.txt")
    page.body.should contain("hidden@example.org")
    page.body.should match(/<iframe[^>]* sandbox=(""|'')/)
    page.body.should_not match(/alert\(3\)|<b>file|<img src=x|<script>alert/)

    body = ask("mail?id=#{email.id}&part=body")
    body.headers["Content-Security-Policy"].should eq("sandbox; default-src 'none'; img-src data:; style-src 'unsafe-inline'")
    body.body.should contain(%(src="data:image/png;base64,iVBORw=="))

    text = ask("mail?id=#{Azu::Mailbox::InboundEmail.receive!("Subject: T\r\n\r\n<i>plain</i>", "relay").id}")
    text.body.should contain("&lt;i&gt;plain&lt;/i&gt;")
    ask("mail?id=0").status_code.should eq(404)
    ask("mail?id=x").status_code.should eq(404)
    ask("mail").status_code.should eq(404)
  end

  MailboxDatabase.each("puts a picture into the HTML only so many times", %w[table]) do |_, _|
    raw = String.build do |io|
      io << "MIME-Version: 1.0\r\nContent-Type: multipart/related; boundary=b\r\n\r\n--b\r\nContent-Type: text/html\r\n\r\n"
      200.times { io << %(<img src="cid:big">\r\n) }
      io << "--b\r\nContent-Type: image/png\r\nContent-ID: <big>\r\nContent-Transfer-Encoding: base64\r\n\r\n" << Base64.strict_encode("x" * 100_000) << "\r\n--b--\r\n"
    end
    email = Azu::Mailbox::InboundEmail.receive!(raw, "relay")
    ask("mail?id=#{email.id}&part=body").body.bytesize.should be < 7_000_000
  end

  MailboxDatabase.each("refuses everyone but the dashboard's page on this machine", %w[table]) do |_, _|
    Azu::Mailbox.routing { route :all, to: ConductorSpec::Support }
    email = Azu::Mailbox::InboundEmail.receive!("Subject: Topsecret\r\n\r\nBody", "relay")
    elsewhere = [{"Host" => "evil.test:4000"}, {"Host" => ""}, {"X-Forwarded-For" => "203.0.113.9, 127.0.0.1"}, {"Forwarded" => "for=203.0.113.9"}]
    {"receive" => draft.to_json, "again" => {id: email.id}.to_json}.each do |tool, body|
      ask(tool, body, headers: PAGE).status_code.should eq(403)
      ask(tool, body, headers: LOCAL.merge({"Origin" => "http://evil.test"})).status_code.should eq(403)
      ask(tool, body, remote: "10.0.0.5").status_code.should eq(403)
      elsewhere.each { |headers| ask(tool, body, headers: LOCAL.merge(headers)).status_code.should eq(403) }
    end
    ["mail?id=#{email.id}", "mail?id=#{email.id}&part=body"].each do |page|
      refused = elsewhere.map { |headers| ask(page, headers: PAGE.merge(headers)) } << ask(page, remote: "10.0.0.5")
      refused.each do |response|
        response.status_code.should eq(403)
        response.body.should_not match(/Topsecret|Body/)
      end
    end
    ConductorSpec.seen.should be_empty
    Azu::Mailbox::InboundEmail.count.should eq(1)
  end

  MailboxDatabase.each("is not there in production", %w[table]) do |_, _|
    email = Azu::Mailbox::InboundEmail.receive!("Subject: Topsecret\r\n\r\nBody", "relay")
    with_azu_env(Azu::Environment::Production) do
      ask("mail?id=#{email.id}").status_code.should eq(418)
      ask("receive", draft).status_code.should eq(418)
      ask("again", {id: email.id}).status_code.should eq(418)
    end
  end

  it "answers 404 while the app does not load azu/mailbox/cql" do
    saved = Azu::Instrumentation.inbound_mail_tools
    Azu::Instrumentation.inbound_mail_tools = nil
    ask("mail?id=1").status_code.should eq(404)
    answer(ask("receive", draft), 404)["error"].as_s.should contain("Azu::Mailbox.bind")
  ensure
    Azu::Instrumentation.inbound_mail_tools = saved
  end

  MailboxDatabase.each("says in the tab whether an answer would be sent", %w[table]) do |_, _|
    Azu::Mailbox::InboundEmail.receive!("Subject: Topsecret\r\n\r\nBody", "relay")
    tab = -> { Azu::Components::DevDashboardComponent.new(Azu::PerformanceMetrics.new).render }
    Azu::Mail.config.transport = Azu::Mail::Transport::Memory.new
    tab.call.should contain("MAIL_URL only records")
    Azu::Mail.config.transport = Azu::Mail::Transport::Smtp.new("mail.example.com")
    html = tab.call
    html.should contain("MAIL_URL sends for real")
    html.should contain("Your mailbox may send a real answer")
    html.should contain("/dev-dashboard/mailbox/mail?id=#{newest.id}")
    html.should_not contain("Topsecret")
  ensure
    Azu::Mail.config.transport = Azu::Mail::Transport::Memory.new
  end
end
