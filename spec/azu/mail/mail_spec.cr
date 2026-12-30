require "../../spec_helper"
require "../../../src/azu/mail"
require "file_utils"

private class FakeSmtp
  getter lines = [] of String
  getter data = ""
  getter port : Int32

  # *replies* overrides the answer to a command (by its first word); *features* are the EHLO lines.
  def initialize(@replies = {} of String => String, @features = ["AUTH PLAIN LOGIN"])
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.local_address.port
    @done = ::Channel(Nil).new(1)
    spawn { serve }
  end

  def wait : Nil
    select
    when @done.receive
    when timeout(5.seconds)
      raise "the fake SMTP server saw no end of conversation"
    end
  ensure
    @server.close
  end

  private def serve : Nil
    client = @server.accept
    client.print "220 fake ready\r\n"
    while line = client.gets
      @lines << line
      word = line.split(' ').first.upcase
      if custom = @replies[word]?
        client.print "#{custom}\r\n"
        next
      end
      case word
      when "EHLO"
        client.print "250-fake\r\n"
        @features.each { |feature| client.print "250-#{feature}\r\n" }
        client.print "250 OK\r\n"
      when "AUTH" then client.print(line.includes?("PLAIN") ? "235 ok\r\n" : "334 VXNlcm5hbWU6\r\n")
      when "DATA"
        client.print "354 go\r\n"
        body = String::Builder.new
        while (row = client.gets(chomp: false)) && row != ".\r\n"
          body << row
        end
        @data = body.to_s
        client.print "250 queued\r\n"
      when "QUIT"
        client.print "221 bye\r\n"
        break
      else client.print "250 ok\r\n"
      end
    end
  rescue IO::Error
  ensure
    client.try(&.close)
    @done.send(nil)
  end
end

private class SpecMailer < Azu::Mailer
  default from: "Spec <spec@example.com>"

  def welcome(name : String, email : String) : Azu::Mail::Message
    mail to: email, subject: "Welcome, #{name}", template: "mailers/spec/welcome", data: {name: name}
  end

  def text_only(email : String) : Azu::Mail::Message
    mail to: email, subject: "Plain", template: "mailers/spec/plain", data: {name: "<b>"}
  end

  def with_file(email : String) : Azu::Mail::Message
    mail to: email, subject: "File", template: "mailers/spec/plain", attachments: [Azu::Mail::Attachment.new("a.txt", "x")]
  end

  def missing(email : String) : Azu::Mail::Message
    mail to: email, subject: "x", template: "mailers/spec/none"
  end
end

private def message(**options) : Azu::Mail::Message
  Azu::Mail::Message.new(**{to: "ada@example.com", from: "noreply@example.com", subject: "Hello", text: "Hi"}.merge(options))
end

private def body_of(part : String) : String
  Base64.decode_string(part.split("\r\n\r\n", 2)[1].split("\r\n--").first)
end

private def with_templates(&)
  dir = File.join(Dir.tempdir, "azu-mail-spec-#{Random::Secure.hex(4)}")
  Dir.mkdir_p(File.join(dir, "mailers/spec"))
  File.write(File.join(dir, "mailers/spec/welcome.html.jinja"), "<p>Hello {{ name }}</p>")
  File.write(File.join(dir, "mailers/spec/welcome.text.jinja"), "Hello {{ name }}")
  File.write(File.join(dir, "mailers/spec/plain.text.jinja"), "Plain {{ name }}")
  config = Azu::Configuration.new
  config.templates.path = dir
  config.mail.transport = Azu::Mail::Transport::Memory.new
  yield config
ensure
  FileUtils.rm_rf(dir) if dir
end

describe Azu::Mail do
  describe Azu::Mail::Address do
    it "reads a bare address and a named one" do
      Azu::Mail::Address.parse("ada@example.com").to_s.should eq("ada@example.com")
      named = Azu::Mail::Address.parse("Ada Lovelace <ada@example.com>")
      named.email.should eq("ada@example.com")
      named.to_s.should eq(%("Ada Lovelace" <ada@example.com>))
      Azu::Mail::Address.new("ada@example.com", "Ädä").to_s.should start_with("=?UTF-8?B?")
    end

    it "refuses what would add a recipient or a header" do
      ["ada@example.com\r\nBcc: eve@example.com", "ada@example.com, eve@example.com", "ada@example.com>\n<eve@example.com", "no-at-sign", "a b@example.com", ""].each do |value|
        expect_raises(Azu::Mail::InvalidAddress) { Azu::Mail::Address.parse(value) }
      end
      expect_raises(Azu::Mail::InvalidAddress) { Azu::Mail::Address.new("ada@example.com", "Ada\r\nBcc: eve@example.com") }
    end
  end

  describe Azu::Mail::Message do
    it "writes a text message with CRLF line ends and no Bcc header" do
      raw = message(bcc: "hidden@example.com", cc: "carl@example.com").to_rfc822
      raw.should contain("From: noreply@example.com\r\n")
      raw.should contain("To: ada@example.com\r\n")
      raw.should contain("Cc: carl@example.com\r\n")
      raw.should contain("Subject: Hello\r\n")
      raw.should contain("Content-Type: text/plain; charset=UTF-8\r\n")
      raw.should_not contain("hidden@example.com")
      raw.gsub("\r\n", "").should_not contain("\n")
      body_of(raw).should eq("Hi")
    end

    it "sends text and HTML as multipart/alternative, HTML last" do
      raw = message(html: "<p>Hi</p>").to_rfc822
      raw.should contain("multipart/alternative")
      raw.index!("text/plain").should be < raw.index!("text/html")
    end

    it "wraps attachments in multipart/mixed" do
      raw = message.attach("report.csv", "a,b\n1,2", "text/csv").to_rfc822
      raw.should contain("multipart/mixed")
      raw.should contain(%(Content-Disposition: attachment; filename="report.csv"))
      raw.should contain(Base64.strict_encode("a,b\n1,2"))
    end

    it "puts inline files next to the HTML body and other files around the whole" do
      raw = message(html: %(<img src="cid:logo.png">)).inline("logo.png", Bytes[1, 2], "image/png").attach("a.txt", "x", "text/plain").to_rfc822
      kinds = raw.scan(/Content-Type: ([\w\/]+)/).map(&.[1])
      kinds.should eq(%w[multipart/mixed multipart/alternative text/plain multipart/related text/html image/png text/plain])
      raw.should contain("Content-ID: <logo.png>\r\nContent-Disposition: inline; filename=\"logo.png\"\r\n")
      raw.scan(/boundary="([^"]+)"/).each { |found| raw.should contain("\r\n--#{found[1]}--") }
    end

    it "refuses inline files it cannot show" do
      expect_raises(Azu::Mail::InvalidMessage, /no HTML body/) { message.inline("a.png", "x", "image/png").to_rfc822 }
      expect_raises(Azu::Mail::InvalidMessage, /same content id/) { message(html: "x").inline("a.png", "x", "image/png").inline("b.png", "x", "image/png", cid: "a.png").to_rfc822 }
      ["my logo.png", "a>\r\nBcc: eve@example.com", ""].each do |id|
        expect_raises(Azu::Mail::InvalidMessage, /content id/) { message.inline("a.png", "x", "image/png", cid: id) }
      end
    end

    it "encodes a non-ASCII subject" do
      raw = message(subject: "Größe ✓").to_rfc822
      raw.should contain("Subject: =?UTF-8?B?#{Base64.strict_encode("Größe ✓")}?=")
    end

    it "lists every recipient once, bcc included" do
      message(cc: "ADA@example.com", bcc: ["b@example.com"]).recipients.map(&.email).should eq(["ada@example.com", "b@example.com"])
    end

    it "refuses a message that cannot be sent" do
      expect_raises(Azu::Mail::InvalidMessage, /subject/) { message(subject: "Hi\r\nBcc: eve@example.com").to_rfc822 }
      expect_raises(Azu::Mail::InvalidMessage, /no body/) { message(text: nil).to_rfc822 }
      expect_raises(Azu::Mail::InvalidMessage, /no sender/) { message(from: nil).to_rfc822 }
      expect_raises(Azu::Mail::InvalidMessage, /line break/) { message.header("X-Tag", "a\r\nBcc: eve@example.com") }
      expect_raises(Azu::Mail::InvalidMessage, /itself/) { message.header("Bcc", "eve@example.com") }
      expect_raises(Azu::Mail::InvalidMessage) { message.attach("../x\r\n", "x") }
    end

    it "survives JSON, attachments included" do
      original = message(html: "<p>Hi</p>").attach("a.bin", Bytes[0, 255, 10])
      copy = Azu::Mail::Message.from_json(original.to_json)
      copy.to.map(&.email).should eq(["ada@example.com"])
      copy.html.should eq("<p>Hi</p>")
      copy.attachments.first.content.should eq(Bytes[0, 255, 10])
      copy.attachments.first.inline?.should be_false
      inline = Azu::Mail::Message.from_json(message(html: "x").inline("l.png", "x", "image/png").to_json)
      inline.attachments.first.content_id.should eq("l.png")
    end
  end

  describe ".deliver" do
    it "hands the message to the transport, with the configured sender when it has none" do
      transport = Azu::Mail::Transport::Memory.new
      original = Azu::Mail.config.from
      Azu::Mail.config.from = "App <app@example.com>"
      message(from: nil).deliver(transport)
      transport.messages.first.from.try(&.email).should eq("app@example.com")
    ensure
      Azu::Mail.config.from = original
    end

    it "keeps test mail in memory by default" do
      Azu::Mail.clear_deliveries
      message.deliver
      Azu::Mail.deliveries.map(&.subject).should eq(["Hello"])
    ensure
      Azu::Mail.clear_deliveries
    end

    it "reports the outcome without addresses" do
      events = [] of Azu::Instrumentation::MailEvent
      Azu::Instrumentation.isolate do
        Azu::Instrumentation.on_mail { |event| events << event }
        message.deliver(Azu::Mail::Transport::Memory.new)
        failing = Azu::Mail::Transport::Smtp.new("127.0.0.1", 1, security: :none)
        expect_raises(Azu::Mail::DeliveryError) { message.deliver(failing) }
      end
      events.map(&.delivered).should eq([true, false])
      events.first.recipients.should eq(1)
      events.last.error.should eq("Azu::Mail::DeliveryError")
      events.to_s.should_not contain("ada@example.com")
    end
  end

  describe Azu::Mailer do
    it "renders both templates, escaping the HTML one only" do
      with_templates do |config|
        mail = SpecMailer.new(config).welcome("<Ada>", "ada@example.com")
        mail.html.should eq("<p>Hello &lt;Ada&gt;</p>")
        mail.text.should eq("Hello <Ada>")
        mail.from.to_s.should eq(%("Spec" <spec@example.com>))
        mail.origin.to_s.should end_with("SpecMailer")
      end
    end

    it "sends a text-only message when there is no HTML template" do
      with_templates do |config|
        mail = SpecMailer.new(config).text_only("ada@example.com")
        mail.html.should be_nil
        mail.text.should eq("Plain <b>")
      end
    end

    it "takes attachments, and links to the app of its own configuration" do
      with_templates do |config|
        config.public_url = "https://shop.example.com/"
        File.write(File.join(config.templates.path.last, "mailers/spec/plain.text.jinja"), "{{ absolute_url('/orders/1') }}")
        SpecMailer.new(config).text_only("ada@example.com").text.should eq("https://shop.example.com/orders/1")
        SpecMailer.new(config).with_file("ada@example.com").attachments.map(&.filename).should eq(["a.txt"])
      end
    end

    it "names the files it looked for when there is no template" do
      with_templates do |config|
        expect_raises(Azu::Mail::InvalidMessage, /mailers\/spec\/none\.html\.jinja/) { SpecMailer.new(config).missing("ada@example.com") }
      end
    end
  end

  describe Azu::Mail::Configuration do
    it "picks the transport from MAIL_URL" do
      Azu::Mail::Configuration.transport_from(nil).should be_a(Azu::Mail::Transport::Memory)
      Azu::Mail::Configuration.transport_from("log:").should be_a(Azu::Mail::Transport::Log)
      smtp = Azu::Mail::Configuration.transport_from("smtps://u:p@smtp.example.com").as(Azu::Mail::Transport::Smtp)
      smtp.port.should eq(465)
      smtp.security.tls?.should be_true
      Azu::Mail::Configuration.transport_from("smtp://smtp.example.com").as(Azu::Mail::Transport::Smtp).port.should eq(587)
    end

    it "refuses a URL it cannot use, and credentials without TLS" do
      expect_raises(Azu::Configuration::BootError, /MAIL_URL/) { Azu::Mail::Configuration.transport_from("http://example.com") }
      expect_raises(Azu::Configuration::BootError, /without TLS/) { Azu::Mail::Configuration.transport_from("smtp://u:p@smtp.example.com?tls=none") }
      Azu::Mail::Configuration.transport_from("smtp://u:p@localhost:1025?tls=none").should be_a(Azu::Mail::Transport::Smtp)
    end

    it "stops a strict boot when mail would only be recorded" do
      config = Azu::Mail::Configuration.new
      config.transport = Azu::Mail::Transport::Log.new
      config.check_boot!(strict: false)
      expect_raises(Azu::Configuration::BootError, /MAIL_URL/) { config.check_boot!(strict: true) }
      config.transport = Azu::Mail::Transport::Smtp.new("smtp.example.com")
      config.check_boot!(strict: true)
    end
  end

  describe Azu::Mail::Transport::File do
    it "writes each message as an .eml only its owner reads" do
      dir = File.join(Dir.tempdir, "azu-mail-files-#{Random::Secure.hex(4)}")
      transport = Azu::Mail::Configuration.transport_from("file:#{dir}")
      transport.should be_a(Azu::Mail::Transport::File)
      transport.real?.should be_false
      2.times { transport.deliver(message(subject: "../../x", bcc: "hidden@example.com")) }

      files = Dir.children(dir)
      files.size.should eq(2)
      files.all?(&.ends_with?(".eml")).should be_true
      path = File.join(dir, files.first)
      File.info(path).permissions.value.should eq(0o600)
      File.read(path).should contain("Subject: ../../x\r\n")
      File.read(path).should_not contain("hidden@example.com")
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "refuses a URL without a directory, and reports a directory it cannot write" do
      expect_raises(Azu::Configuration::BootError, /directory/) { Azu::Mail::Configuration.transport_from("file:") }
      error = expect_raises(Azu::Mail::DeliveryError) { Azu::Mail::Transport::File.new("/dev/null/mails").deliver(message) }
      error.retry?.should be_false
    end
  end

  describe Azu::Mail::Transport::Smtp do
    it "authenticates, names every recipient and sends the message dot-stuffed" do
      server = FakeSmtp.new
      smtp = Azu::Mail::Transport::Smtp.new("127.0.0.1", server.port, "user", "secret", :none, helo: "example.com")
      smtp.deliver(message(bcc: "hidden@example.com", text: "one\n.two\n"))
      server.wait

      server.lines.should contain("EHLO example.com")
      server.lines.should contain("AUTH PLAIN #{Base64.strict_encode("\0user\0secret")}")
      server.lines.should contain("MAIL FROM:<noreply@example.com>")
      server.lines.should contain("RCPT TO:<ada@example.com>")
      server.lines.should contain("RCPT TO:<hidden@example.com>")
      server.data.should contain("Subject: Hello\r\n")
      server.data.should_not contain("hidden@example.com")
      body_of(server.data).should eq("one\r\n.two\r\n")
    end

    it "falls back to AUTH LOGIN" do
      server = FakeSmtp.new(features: ["AUTH LOGIN"], replies: {Base64.strict_encode("user").upcase => "334 UGFzc3dvcmQ6", Base64.strict_encode("secret").upcase => "235 ok"})
      Azu::Mail::Transport::Smtp.new("127.0.0.1", server.port, "user", "secret", :none).deliver(message)
      server.wait
      server.lines.should contain("AUTH LOGIN")
    end

    it "reports a permanent refusal as not worth a retry, and a temporary one as worth it" do
      permanent = FakeSmtp.new(replies: {"RCPT" => "550 no such user ada@example.com"})
      error = expect_raises(Azu::Mail::DeliveryError) { Azu::Mail::Transport::Smtp.new("127.0.0.1", permanent.port, security: :none).deliver(message) }
      error.retry?.should be_false
      error.message.to_s.should_not contain("ada@example.com")
      permanent.wait

      temporary = FakeSmtp.new(replies: {"MAIL" => "451 try later"})
      error = expect_raises(Azu::Mail::DeliveryError) { Azu::Mail::Transport::Smtp.new("127.0.0.1", temporary.port, security: :none).deliver(message) }
      error.retry?.should be_true
      temporary.wait
    end

    it "refuses to start TLS-less when STARTTLS is required and the server does not offer it" do
      server = FakeSmtp.new(replies: {"STARTTLS" => "502 not implemented"})
      error = expect_raises(Azu::Mail::DeliveryError) { Azu::Mail::Transport::Smtp.new("127.0.0.1", server.port).deliver(message) }
      error.retry?.should be_false
      server.wait
      server.lines.none?(&.starts_with?("MAIL")).should be_true
    end
  end
end

describe "Azu::Configuration#check_boot with azu/mail" do
  it "treats CI's pipeline environment as a test process" do
    original = ENV["CRYSTAL_ENV"]?
    ENV["CRYSTAL_ENV"] = "pipeline"
    begin
      Azu::Mail::Configuration.test_process?.should be_true
      Azu::Mail::Configuration.transport_from(nil).should be_a(Azu::Mail::Transport::Memory)

      config = Azu::Configuration.new
      config.env = Azu::Environment::Production
      config.host = "127.0.0.1"
      config.mail.transport = Azu::Mail::Transport::Log.new
      config.check_boot

      ENV["CRYSTAL_ENV"] = "development"
      Azu::Mail::Configuration.test_process?.should be_false
      Azu::Mail::Configuration.transport_from(nil).should be_a(Azu::Mail::Transport::Log)
    ensure
      ENV["CRYSTAL_ENV"] = original
    end
  end

  it "refuses a production boot without a real transport, except in a test process" do
    storage_url = ENV["STORAGE_URL"]?
    ENV["STORAGE_URL"] = "disk:unused" # see AI_API_KEY below; the first check already chooses the service
    config = Azu::Configuration.new
    config.env = Azu::Environment::Production
    config.host = "127.0.0.1"
    config.mail.transport = Azu::Mail::Transport::Log.new
    config.check_boot # CRYSTAL_ENV is test (or pipeline, in CI) here

    original = ENV["CRYSTAL_ENV"]?
    ai_key = ENV["AI_API_KEY"]?
    ENV["CRYSTAL_ENV"] = "production"
    # With every spec in one program azu/ai and azu/storage are loaded too, and check their own part.
    ENV["AI_API_KEY"] = "unused"
    begin
      expect_raises(Azu::Configuration::BootError, /MAIL_URL/) { config.check_boot }
      config.mail.transport = Azu::Mail::Transport::Smtp.new("smtp.example.com")
      config.check_boot
    ensure
      ENV["CRYSTAL_ENV"] = original
      ENV["AI_API_KEY"] = ai_key
      ENV["STORAGE_URL"] = storage_url
    end
  end
end
