require "../../../spec_helper"
require "log/spec"
require "./amazon"

private RAW = "Subject: Hi\r\n\r\nHéllo\r\n"

private def ses(limits = Azu::Mailbox::Limits.new, &)
  amazon = FakeAmazon.new
  IngressSpec.open(limits) do |client, mailbox|
    mailbox.ses_topic = FakeAmazon::TOPIC
    mailbox.ses_bucket = "mails"
    mailbox.amazon = amazon
    Azu::Mailbox::Topic.forget_certificates
    before = {"AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN"}.map { |name| {name, ENV[name]?} }
    ENV["AWS_ACCESS_KEY_ID"], ENV["AWS_SECRET_ACCESS_KEY"], ENV["AWS_SESSION_TOKEN"] = "AKID", "secret", nil
    begin
      yield client, amazon, mailbox
    ensure
      before.each { |name, value| ENV[name] = value }
    end
  end
ensure
  amazon.try(&.close)
end

private def post(client, body : String) : Int32
  client.post("/inbound/ses", headers: {"Content-Type" => "text/plain; charset=UTF-8"}, body: body).status_code
end

private def notify(client, message : String, **options) : Int32
  post(client, FakeAmazon.message("Notification", message, **options))
end

private def stored(key = "in/m1", bucket = "mails") : String
  FakeAmazon.mail(nil, action: {type: "S3", bucketName: bucket, objectKey: key})
end

describe "Azu::Mailbox.app for Amazon SES" do
  MailboxDatabase.each("keeps a mail for each recipient, once, with either signature") do |_, _|
    ses do |client, amazon|
      message = FakeAmazon.mail(RAW, %w[a@example.org b@example.org])
      {"1", "2", "2"}.each { |version| notify(client, message, version: version).should eq(204) }
      notify(client, message, more: {"Subject" => "Amazon SES Email Receipt Notification"}).should eq(204)
      IngressSpec.kept.should eq([{"ses", "a@example.org"}, {"ses", "b@example.org"}])
      IngressSpec.raw.should eq(RAW)
      amazon.asked.should eq([FakeAmazon::CERT]) # the certificate is kept
    end
  end

  MailboxDatabase.each("reads a mail in Base64 to its last byte", %w[table]) do |_, _|
    ses do |client, _|
      notify(client, FakeAmazon.mail(Base64.encode(IngressSpec::MAIL))).should eq(204)
      IngressSpec.raw.to_slice.should eq(IngressSpec::MAIL.to_slice)
      notify(client, FakeAmazon.mail("no header")).should eq(204)
      IngressSpec.raw(1).should eq("no header")
    end
  end

  MailboxDatabase.each("reads a mail from the bucket") do |_, _|
    ses do |client, amazon|
      amazon.objects["in/m 1+ü"] = IngressSpec::MAIL
      amazon.objects["in/m%201%2B%C3%BC"] = IngressSpec::MAIL
      notify(client, stored("in/m 1+ü")).should eq(204)
      IngressSpec.raw.to_slice.should eq(IngressSpec::MAIL.to_slice)
      amazon.asked.last.should eq("https://mails.s3.eu-west-1.amazonaws.com/in/m%201%2B%C3%BC")
    end
  end

  MailboxDatabase.each("confirms the subscription, and nothing else", %w[table]) do |_, _|
    ses do |client, amazon|
      address = "#{FakeAmazon::HOST}/?Action=ConfirmSubscription&TopicArn=#{FakeAmazon::TOPIC}&Token=t"
      confirm = {"SubscribeURL" => address, "Token" => "t"}
      post(client, FakeAmazon.message("SubscriptionConfirmation", "You have chosen", more: confirm)).should eq(204)
      amazon.asked.should eq([FakeAmazon::CERT, address])

      amazon.asked.clear
      post(client, FakeAmazon.message("UnsubscribeConfirmation", "You have chosen", more: confirm)).should eq(204)
      {"AMAZON_SES_SETUP", %({"notificationType":"AmazonSnsSubscriptionSucceeded"}), "[]", %({"notificationType":"Bounce","content":"a"})}.each { |text| notify(client, text).should eq(204) }
      amazon.asked.should be_empty

      amazon.failures << 500
      post(client, FakeAmazon.message("SubscriptionConfirmation", "You have chosen", more: confirm)).should eq(503)
      elsewhere = confirm.merge({"SubscribeURL" => "http://169.254.169.254/latest"})
      amazon.asked.clear
      post(client, FakeAmazon.message("SubscriptionConfirmation", "You have chosen", more: elsewhere)).should eq(401)
      amazon.asked.should be_empty
      IngressSpec.kept.should be_empty
    end
  end

  MailboxDatabase.each("takes nothing that was changed after it was signed", %w[table]) do |_, _|
    ses do |client, _|
      message = FakeAmazon.mail(RAW)
      more = {"Subject" => "s"}
      {"Message" => FakeAmazon.mail("Subject: forged\r\n\r\n"), "MessageId" => "m-2", "Subject" => "t", "Timestamp" => "2027-01-01T00:00:00.000Z",
       "Type" => "Other", "Token" => "t", "SubscribeURL" => "x", "SignatureVersion" => "2", "Signature" => Base64.strict_encode("x" * 256)}.each do |name, value|
        notify(client, message, more: more, forge: {name => value.as(String?)}).should eq(401)
      end
      {"SignatureVersion" => "3", "Signature" => "?"}.each { |name, value| notify(client, message, forge: {name => value.as(String?)}).should eq(401) }
      %w[Message MessageId Timestamp Signature SignatureVersion SigningCertURL TopicArn].each do |name|
        notify(client, message, forge: {name => nil.as(String?)}).should eq(401)
      end
      IngressSpec.kept.should be_empty
      notify(client, message, more: more).should eq(204)
    end
  end

  MailboxDatabase.each("asks for nothing on behalf of another topic, or at another address", %w[table]) do |_, _|
    ses do |client, amazon|
      message = FakeAmazon.mail(RAW)
      notify(client, message, more: {"TopicArn" => "arn:aws:sns:eu-west-1:999999999999:mail"}).should eq(401)
      ["http://sns.eu-west-1.amazonaws.com/a.pem", "https://sns.eu-west-1.amazonaws.com.evil.example/a.pem", "https://sns.eu-west-1.amazonaws.com@evil.example/a.pem",
       "https://user@sns.eu-west-1.amazonaws.com/a.pem", "https://sns.eu-west-1.amazonaws.com:8443/a.pem", "https://sns.us-east-1.amazonaws.com/a.pem",
       "https://bucket.s3.eu-west-1.amazonaws.com/a.pem", "https://sns.eu-west-1.amazonaws.com/a", "https://sns.eu-west-1.amazonaws.com/?a.pem",
       "https://sns.eu-west-1.amazonaws.com/a/../b.pem", "https://127.0.0.1/a.pem", "file:///etc/a.pem", "a.pem", "", "https://[::1/a.pem"].each do |address|
        notify(client, message, forge: {"SigningCertURL" => address.as(String?)}).should eq(401)
      end
      amazon.asked.should be_empty
    end
  end

  MailboxDatabase.each("does not follow a redirect, and asks again later when Amazon is down", %w[table]) do |_, _|
    ses do |client, amazon|
      message = FakeAmazon.mail(RAW)
      amazon.redirect = "http://127.0.0.1/other.pem"
      notify(client, message).should eq(503)
      amazon.redirect = nil
      amazon.failures << 500 << 404
      2.times { notify(client, message).should eq(503) }
      notify(client, message).should eq(204)

      amazon.objects["in/m1"] = "Subject: b\r\n\r\n"
      amazon.failures << 500
      2.times { |index| notify(client, stored).should eq(index.zero? ? 503 : 204) }
      IngressSpec.kept.size.should eq(2)
    end
  end

  MailboxDatabase.each("reads no other bucket, and says what is missing", %w[table]) do |_, _|
    ses do |client, amazon, mailbox|
      notify(client, stored).should eq(503) # no such object
      asked = amazon.asked.size
      Log.capture("azu.mailbox") do |logs|
        notify(client, stored(bucket: "other")).should eq(503)
        logs.check(:error, /MAILBOX_SES_BUCKET/)
        mailbox.ses_bucket = nil
        notify(client, stored).should eq(503)
        logs.check(:error, /MAILBOX_SES_BUCKET/)
        notify(client, FakeAmazon.mail(nil)).should eq(422)
        logs.check(:warn, /No raw mail/)
        logs.entry.message.should_not match(/example|in\/m1/)
      end
      amazon.asked.size.should eq(asked)
      IngressSpec.kept.should be_empty
    end
  end

  MailboxDatabase.each("refuses what is too large, or no message", %w[table]) do |_, _|
    ses(Azu::Mailbox::Limits.new(bytes: 100)) do |client, amazon|
      notify(client, FakeAmazon.mail("x" * 101)).should eq(413)
      amazon.objects["in/m1"] = "x" * 101
      notify(client, stored).should eq(413)
      amazon.objects["in/m1"] = "x" * 100
      notify(client, stored).should eq(204)
      post(client, %("#{"x" * 1_100_000}")).should eq(413)
      {"", "{", "[]", "1", %({"TopicArn":1})}.each { |body| {401, 422}.should contain(post(client, body)) }
    end
  end

  MailboxDatabase.each("is off without a topic", %w[table]) do |_, _|
    ses do |client, _, mailbox|
      mailbox.ses_topic = nil
      notify(client, FakeAmazon.mail(RAW)).should eq(404)
    end
  end

  describe Azu::Mailbox::Configuration do
    it "stops a start with a topic that is none" do
      config = Azu::Configuration.new
      Azu::Mailbox.app(config)
      config.mailbox.ses_topic = FakeAmazon::TOPIC
      config.mailbox.check_boot!(strict: true)
      {"mail", "arn:aws:sqs:eu-west-1:123456789012:mail", "arn:aws:sns:evil.example/:1:mail"}.each do |topic|
        config.mailbox.ses_topic = topic
        expect_raises(Azu::Configuration::BootError, "MAILBOX_SES_TOPIC") { config.mailbox.check_boot!(strict: false) }
      end
    end
  end
end

describe Azu::Mailbox::Topic do
  it "knows the hosts of its region" do
    china = Azu::Mailbox::Topic.parse?("arn:aws-cn:sns:cn-north-1:123456789012:mail").should_not be_nil
    china.address?("https://sns.cn-north-1.amazonaws.com.cn/a.pem").should_not be_nil
    china.address?("https://sns.cn-north-1.amazonaws.com/a.pem").should be_nil
  end
end
