require "../../../spec_helper"
require "log/spec"
require "./app"

private alias Mailbox = Azu::Mailbox

private MAIL = IngressSpec::MAIL

private def relay(client, raw = MAIL, headers = IngressSpec.basic, recipient : String? = "Support@example.org")
  headers = headers.dup
  headers["Content-Type"] ||= "message/rfc822"
  headers["X-Original-To"] = recipient if recipient
  client.post("/inbound/relay", headers: headers, body: raw)
end

private def postmark(client, body, headers = IngressSpec.basic)
  client.post("/inbound/postmark", headers: headers, json: body)
end

private def sendgrid(client, fields, headers = IngressSpec.basic)
  type, body = IngressSpec.form(fields)
  client.post("/inbound/sendgrid", headers: headers.dup.merge!(type), body: body)
end

private def signed(token = Random::Secure.hex(25), time = Azu::Clock.now, key = IngressSpec::KEY) : Hash(String, String)
  timestamp = time.to_unix.to_s
  {"timestamp" => timestamp, "token" => token, "signature" => OpenSSL::HMAC.hexdigest(:sha256, key, timestamp + token)}
end

private def mailgun(client, fields, multipart = false)
  return client.post("/inbound/mailgun/mime", form: fields) unless multipart
  headers, body = IngressSpec.form(fields)
  client.post("/inbound/mailgun/mime", headers: headers, body: body)
end

private def mail(raw = MAIL, recipient = "support@example.org")
  {"body-mime" => raw, "recipient" => recipient}
end

private def with_env(vars : Hash(String, String?), & : ->) : Nil
  before = vars.keys.to_h { |name| {name, ENV[name]?} }
  vars.each { |name, value| ENV[name] = value }
  yield
ensure
  before.try &.each { |name, value| ENV[name] = value }
end

# The database, or the storage, does not answer.
private class Down < Mailbox::Sources
  def initialize(@error : Exception)
  end

  def keep(email : Mailbox::InboundEmail, raw : Bytes) : Nil
    raise @error
  end

  def read?(email : Mailbox::InboundEmail) : Bytes?
  end

  def forget(email : Mailbox::InboundEmail) : Nil
  end
end

describe "Azu::Mailbox.app" do
  MailboxDatabase.each("keeps a mail of each provider as it came") do |_, _|
    IngressSpec.open do |client|
      text = "Subject: Héllo\r\n\r\nHi"
      relay(client).status_code.should eq(204)
      postmark(client, {"RawEmail" => text, "OriginalRecipient" => "a@example.org", "Attachments" => [{"Name" => "x"}]}).status_code.should eq(204)
      sendgrid(client, {"envelope" => %({"to":["b@example.org"],"from":"x@example.com"}), "email" => MAIL}).status_code.should eq(204)
      mailgun(client, signed.merge(mail)).status_code.should eq(204)
      mailgun(client, signed.merge(mail(recipient: "c@example.org")), multipart: true).status_code.should eq(204)

      IngressSpec.kept.should eq([{"relay", "support@example.org"}, {"postmark", "a@example.org"}, {"sendgrid", "b@example.org"},
                                  {"mailgun", "c@example.org"}])
      {0 => MAIL, 1 => text, 2 => MAIL, 3 => MAIL}.each { |index, raw| IngressSpec.raw(index).to_slice.should eq(raw.to_slice) }
    end
  end

  MailboxDatabase.each("keeps a mail for each recipient, and one that comes again once", %w[table]) do |_, _|
    IngressSpec.open do |client|
      2.times do
        sendgrid(client, {"email" => MAIL, "envelope" => %({"to":["a@example.org","b@example.org","a@example.org"]})}).status_code.should eq(204)
        mailgun(client, signed.merge(mail(recipient: "c@example.org, d@example.org"))).status_code.should eq(204)
      end
      IngressSpec.kept.map(&.last).should eq(%w[a@example.org b@example.org c@example.org d@example.org])
    end
  end

  MailboxDatabase.each("keeps a mail without a recipient", %w[table]) do |_, _|
    IngressSpec.open do |client|
      relay(client, "a", recipient: nil).status_code.should eq(204)
      postmark(client, {"RawEmail" => "b"}).status_code.should eq(204)
      sendgrid(client, {"email" => "c"}).status_code.should eq(204)
      sendgrid(client, {"email" => "d", "envelope" => "not json"}).status_code.should eq(204)
      sendgrid(client, {"email" => "e", "envelope" => %({"to":"x@example.org"})}).status_code.should eq(204)
      mailgun(client, signed.merge({"body-mime" => "f"})).status_code.should eq(204)
      IngressSpec.kept.map(&.last).should eq([nil] * 6)
    end
  end

  MailboxDatabase.each("lets nobody in without the secret", %w[table]) do |_, _|
    IngressSpec.open do |client|
      {HTTP::Headers.new, IngressSpec.basic("wrong"), IngressSpec.basic(""), IngressSpec.basic(IngressSpec::PASSWORD + "x"),
       HTTP::Headers{"Authorization" => "Bearer #{IngressSpec::PASSWORD}"}, HTTP::Headers{"Authorization" => "Basic ???"}}.each do |headers|
        {relay(client, headers: headers), postmark(client, {"RawEmail" => MAIL}, headers), sendgrid(client, {"email" => MAIL}, headers)}.each do |response|
          response.status_code.should eq(401)
          response.headers["WWW-Authenticate"].should start_with("Basic")
        end
      end
      {signed(key: "other"), signed.merge({"signature" => ""}), signed.merge({"token" => "x"}), signed.merge({"timestamp" => "x"}),
       signed.reject("signature"), signed.reject("token"), signed.reject("timestamp")}.each do |fields|
        mailgun(client, fields.merge(mail)).status_code.should eq(401)
      end
      IngressSpec.kept.should be_empty
    end
  end

  MailboxDatabase.each("has no address for a provider that is not set up", %w[table]) do |_, _|
    IngressSpec.open do |client, mailbox|
      mailbox.relay_password = mailbox.postmark_password = mailbox.sendgrid_password = mailbox.mailgun_signing_key = nil
      {relay(client), postmark(client, {"RawEmail" => MAIL}), sendgrid(client, {"email" => MAIL}), mailgun(client, signed.merge(mail)),
       relay(client, headers: IngressSpec.basic(""))}.each(&.status_code.should(eq(404)))
      IngressSpec.kept.should be_empty
    end
  end

  MailboxDatabase.each("says which setting is missing when no raw mail comes", %w[table]) do |_, _|
    IngressSpec.open do |client|
      Log.capture("azu.mailbox") do |logs|
        postmark(client, {"TextBody" => "Hi"}).status_code.should eq(422)
        logs.check(:warn, /Include raw email content/)
        sendgrid(client, {"text" => "Hi"}).status_code.should eq(422)
        logs.check(:warn, /POST the raw, full MIME message/)
        mailgun(client, signed.merge({"body-plain" => "Hi"})).status_code.should eq(422)
        logs.check(:warn, /ends in \/mime/)
        relay(client, "").status_code.should eq(422)
      end
      relay(client, headers: IngressSpec.basic.merge!({"Content-Type" => "text/plain"})).status_code.should eq(415)
      client.post("/inbound/postmark", headers: IngressSpec.basic, body: "{").status_code.should eq(422)
      client.post("/inbound/postmark", headers: IngressSpec.basic, body: "[]").status_code.should eq(422)
      client.post("/inbound/sendgrid", headers: IngressSpec.basic.merge!({"Content-Type" => "multipart/form-data; boundary=x"}), body: "nothing").status_code.should eq(422)
      client.post("/inbound/sendgrid", headers: IngressSpec.basic.merge!({"Content-Type" => "multipart/form-data"}), body: "nothing").status_code.should eq(422)
      IngressSpec.kept.should be_empty
    end
  end

  MailboxDatabase.each("refuses one that is too large in the provider's words for good", %w[table]) do |_, _|
    IngressSpec.open(Mailbox::Limits.new(bytes: 100)) do |client|
      large = "x" * 101
      relay(client, large).status_code.should eq(413)
      postmark(client, {"RawEmail" => large}).status_code.should eq(403)
      sendgrid(client, {"email" => large}).status_code.should eq(413)
      mailgun(client, signed.merge(mail(large))).status_code.should eq(406)
      mailgun(client, signed.merge(mail(large)), multipart: true).status_code.should eq(406)
      IngressSpec.kept.should be_empty
      relay(client, "x" * 100).status_code.should eq(204)

      # A body no mail within the limit can have is not read to its end
      huge = "x" * 5_000_000
      relay(client, huge).status_code.should eq(413)
      postmark(client, {"RawEmail" => "a", "HtmlBody" => huge}).status_code.should eq(403)
      sendgrid(client, {"email" => "a", "html" => huge}).status_code.should eq(413)
      mailgun(client, signed.merge(mail("a")).merge({"x" => huge})).status_code.should eq(406)
    end
  end

  MailboxDatabase.each("asks for the mail again when it could not be kept", %w[table]) do |_, _|
    IngressSpec.open do |client, mailbox|
      sources = mailbox.sources
      fields = signed.merge(mail)
      {DB::ConnectionRefused.new, CQL::Error.new("down"), IO::Error.new("down"), Azu::Storage::ServiceError.new("down", retry: true)}.each do |error|
        mailbox.sources = Down.new(error)
        response = mailgun(client, fields)
        {response.status_code, response.body.includes?("down")}.should eq({503, false})
      end
      mailbox.sources = sources
      mailgun(client, fields).status_code.should eq(204)
      IngressSpec.kept.size.should eq(1)
    end
  end

  MailboxDatabase.each("exempts its own addresses from the CSRF check and no others", %w[table]) do |_, _|
    IngressSpec.open do |client|
      relay(client).status_code.should eq(204)
      {"/inbound", "/inbound/other", "/inbound/relay/x", "/relay", "/other"}.each { |path| client.post(path).status_code.should eq(403) }
    end
  end

  MailboxDatabase.each("logs no address and no text", %w[table]) do |_, _|
    IngressSpec.open do |client|
      Log.capture("azu.mailbox", :trace) do |logs|
        relay(client)
        logs.check(:info, /Kept inbound mail \d+ from relay \(\d+ bytes\)/)
        relay(client)
        logs.check(:info, /came again/)
        logs.entry.message.should_not match(/example|Hi/)
      end
    end
  end

  describe "a token of Mailgun" do
    MailboxDatabase.each("is good for one mail", %w[table]) do |_, _|
      IngressSpec.open do |client|
        token = signed
        mailgun(client, token.merge(mail)).status_code.should eq(204)
        mailgun(client, token.merge(mail)).status_code.should eq(204) # Mailgun did not hear the answer
        mailgun(client, token.merge(mail("Subject: forged\r\n\r\n"))).status_code.should eq(401)
        mailgun(client, token.merge(mail(recipient: "boss@example.org"))).status_code.should eq(401)
        IngressSpec.kept.should eq([{"mailgun", "support@example.org"}])
      end
    end

    MailboxDatabase.each("is good for one of many at the same moment", %w[table]) do |_, _|
      IngressSpec.open do |client|
        token = signed
        answers = Channel(Int32).new
        10.times { |index| spawn { answers.send(mailgun(client, token.merge(mail("Subject: #{index}\r\n\r\n"))).status_code) } }
        Array.new(10) { answers.receive }.tally.should eq({204 => 1, 401 => 9})
      end
    end

    MailboxDatabase.each("ends", %w[table]) do |_, _|
      IngressSpec.open do |client|
        now = Azu::Clock.now
        mailgun(client, signed(time: now - 6.minutes).merge(mail)).status_code.should eq(401)
        mailgun(client, signed(time: now + 6.minutes).merge(mail)).status_code.should eq(401)
        mailgun(client, signed(time: now - 4.minutes).merge(mail)).status_code.should eq(204)
      end
    end
  end

  describe Mailbox::Replays do
    it "forgets a token once it is too old to pass (memory)" do
      with_fake_clock do |clock|
        replays = Mailbox::Replays::Memory.new
        {replays.fresh?("a", "1"), replays.fresh?("a", "1"), replays.fresh?("a", "2")}.should eq({true, true, false})
        clock.advance(11.minutes)
        {replays.fresh?("b", "1"), replays.size}.should eq({true, 1})
      end
    end

    it "is shared by processes with Redis" do
      name = Random::Secure.hex(8)
      client = Azu::Redis.acquire(Azu::Redis::Config.new(url: ENV.fetch("AZU_TEST_REDIS_URL", "redis://localhost:6379/0")))
      one, two = Array.new(2) { Mailbox::Replays::Redis.new(client) }
      {one.fresh?(name, "1"), two.fresh?(name, "1"), two.fresh?(name, "2")}.should eq({true, true, false})
      client.run { |redis| redis.ttl(client.key("azu:mailbox:token:#{name}")) }.should be_close(600, 5)
    end
  end

  describe "at boot" do
    it "refuses, in production, no provider and a password that can be guessed" do
      config = Azu::Configuration.new
      config.mailbox.check_boot!(strict: true) # nothing is mounted
      Azu::Mailbox.app(config)
      config.mailbox.check_boot!(strict: false)
      expect_raises(Azu::Configuration::BootError, "MAILBOX_RELAY_PASSWORD") { config.mailbox.check_boot!(strict: true) }
      config.mailbox.mailgun_signing_key = ""
      expect_raises(Azu::Configuration::BootError, "from nobody") { config.mailbox.check_boot!(strict: true) }
      config.mailbox.postmark_password = "short"
      expect_raises(Azu::Configuration::BootError, "MAILBOX_POSTMARK_PASSWORD") { config.mailbox.check_boot!(strict: true) }
      config.mailbox.postmark_password = "x" * 20
      config.mailbox.check_boot!(strict: true)
    end

    it "reads the environment, and shows no secret" do
      with_env({"MAILBOX_RELAY_PASSWORD" => "one", "MAILBOX_POSTMARK_PASSWORD" => "two", "MAILBOX_SENDGRID_PASSWORD" => "three",
                "MAILBOX_MAILGUN_SIGNING_KEY" => "four"} of String => String?) do
        config = Mailbox::Configuration.new
        {config.relay_password, config.postmark_password, config.sendgrid_password, config.mailgun_signing_key}.should eq({"one", "two", "three", "four"})
        config.inspect.should_not match(/one|two|three|four/)
      end
    end
  end
end
