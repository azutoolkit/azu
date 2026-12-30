require "../../spec_helper"
require "../../../src/azu/mail/postmark"
require "../../../src/azu/mail/resend"
require "../../../src/azu/mail/sendgrid"
require "../../../src/azu/mail/ses"

private alias Transport = Azu::Mail::Transport

private record Received, path : String, headers : HTTP::Headers, body : JSON::Any

# A provider that answers *status*, and what it was sent.
private def provider(status : Int32 = 200, answer : String = "{}", headers = {} of String => String, & : URI, Array(Received) ->) : Nil
  received = [] of Received
  server = HTTP::Server.new do |context|
    received << Received.new(context.request.path, context.request.headers, JSON.parse(context.request.body.not_nil!))
    context.response.status_code = status
    headers.each { |name, value| context.response.headers[name] = value }
    context.response.print answer
  end
  address = server.bind_tcp("127.0.0.1", 0)
  spawn { server.listen }
  begin
    yield URI.parse("http://127.0.0.1:#{address.port}/send"), received
  ensure
    server.close
  end
end

private def message : Azu::Mail::Message
  Azu::Mail::Message.new(
    to: [Azu::Mail::Address.new("ada@example.com", "Größe \"G\""), Azu::Mail::Address.new("bob@example.com")], cc: "ADA@example.com", bcc: "hidden@example.com", reply_to: "help@example.com",
    from: "Shop <shop@example.com>", subject: "Größe", text: "Hi", html: %(<img src="cid:logo.png">),
  ).header("X-Order", "7").inline("logo.png", Bytes[1, 2], "image/png").attach("a.txt", "x", "text/plain")
end

private def sent(transport : Transport::Api) : Received
  result = nil
  provider do |uri, received|
    transport.endpoint = uri
    transport.deliver(message)
    result = received.first
  end
  result.not_nil!
end

private def with_env(values : Hash(String, String?), &)
  saved = values.keys.to_h { |name| {name, ENV[name]?} }
  values.each { |name, value| ENV[name] = value }
  yield
ensure
  saved.try &.each { |name, value| ENV[name] = value }
end

private AWS = {"AWS_ACCESS_KEY_ID" => "AKID", "AWS_SECRET_ACCESS_KEY" => "hidden-secret", "AWS_SESSION_TOKEN" => nil} of String => String?

private def from_url(url : String) : Transport
  Azu::Mail::Configuration.transport_from(url)
end

describe "mail provider transports" do
  it "sends the whole message to Postmark" do
    got = sent(Transport::Postmark.new("token", "broadcasts"))
    got.headers["X-Postmark-Server-Token"].should eq("token")
    got.headers["Content-Type"].should eq("application/json")
    body = got.body
    body["From"].should eq(%("Shop" <shop@example.com>))
    body["To"].should eq(%("Größe \\"G\\"" <ada@example.com>, bob@example.com))
    body["Bcc"].should eq("hidden@example.com")
    body["ReplyTo"].should eq("help@example.com")
    body["Subject"].should eq("Größe")
    {body["TextBody"], body["HtmlBody"], body["MessageStream"]}.should eq({"Hi", %(<img src="cid:logo.png">), "broadcasts"})
    body["Headers"].should eq(JSON.parse(%([{"Name": "X-Order", "Value": "7"}])))
    body["Attachments"].should eq(JSON.parse(%([
      {"Name": "logo.png", "ContentType": "image/png", "Content": "AQI=", "ContentID": "cid:logo.png"},
      {"Name": "a.txt", "ContentType": "text/plain", "Content": "eA=="}])))
  end

  it "sends the whole message to Resend" do
    got = sent(Transport::Resend.new("key"))
    got.headers["Authorization"].should eq("Bearer key")
    got.headers["User-Agent"].should eq("azu")
    body = got.body
    body["to"].should eq([%("Größe \\"G\\"" <ada@example.com>), "bob@example.com"])
    {body["cc"], body["bcc"], body["reply_to"]}.should eq({["ADA@example.com"], ["hidden@example.com"], "help@example.com"})
    body["headers"].should eq({"X-Order" => "7"})
    body["attachments"][0].should eq(JSON.parse(%({"filename": "logo.png", "content_type": "image/png", "content": "AQI=", "content_id": "logo.png"})))
    body["attachments"][1].as_h.has_key?("content_id").should be_false
  end

  it "sends the whole message to SendGrid, each address once and the text first" do
    got = sent(Transport::SendGrid.new("key"))
    got.headers["Authorization"].should eq("Bearer key")
    body = got.body
    recipients = body["personalizations"][0]
    recipients["to"].as_a.map(&.["email"]).should eq(["ada@example.com", "bob@example.com"])
    recipients.as_h.has_key?("cc").should be_false
    recipients["bcc"][0]["email"].should eq("hidden@example.com")
    body["content"].as_a.map(&.["type"]).should eq(["text/plain", "text/html"])
    body["attachments"].as_a.map(&.["disposition"]).should eq(["inline", "attachment"])
  end

  it "sends Amazon SES the message SMTP would send, signed, with bcc in the envelope only" do
    got = sent(Transport::Ses.new("eu-west-1", Azu::Cloud::Credentials.new("AKID", "secret", "session"), "orders"))
    got.headers["Authorization"].should match(/\AAWS4-HMAC-SHA256 Credential=AKID\/\d{8}\/eu-west-1\/ses\/aws4_request, SignedHeaders=host;x-amz-date;x-amz-security-token, Signature=[0-9a-f]{64}\z/)
    got.body["ConfigurationSetName"].should eq("orders")
    got.body["Destination"]["BccAddresses"].should eq(["hidden@example.com"])
    raw = Base64.decode_string(got.body["Content"]["Raw"]["Data"].as_s)
    raw.should contain("multipart/related")
    raw.should_not contain("hidden@example.com")
  end

  it "says what to try again, and never quotes the provider's sentence" do
    answer = %({"ErrorCode": 406, "Message": "ada@example.com is inactive"})
    {422 => false, 401 => false, 302 => false, 408 => true, 429 => true, 500 => true, 503 => true}.each do |status, again|
      provider(status, answer, {"Location" => "http://127.0.0.1:1/"}) do |uri, received|
        transport = Transport::Postmark.new("hidden-token")
        transport.endpoint = uri
        error = expect_raises(Azu::Mail::DeliveryError, "#{status}, 406") { transport.deliver(message) }
        error.retry?.should eq(again)
        error.message.to_s.should_not match(/ada@|hidden/)
        received.size.should eq(1)
      end
    end
  end

  it "takes the code of SES from its header, and shows no code that is not one" do
    provider(400, "{}", {"x-amzn-ErrorType" => "MessageRejected:http://internal.amazon.com/"}) do |uri, _|
      transport = Transport::Ses.new("eu-west-1", Azu::Cloud::Credentials.new("a", "b"))
      transport.endpoint = uri
      expect_raises(Azu::Mail::DeliveryError, "(400, MessageRejected)") { transport.deliver(message) }
    end
    provider(422, %({"name": "ada@example.com is wrong"})) do |uri, _|
      transport = Transport::Resend.new("key")
      transport.endpoint = uri
      expect_raises(Azu::Mail::DeliveryError, "(422)") { transport.deliver(message) }
    end
  end

  it "tries again after a refused connection, and after a provider that never answers" do
    closed = TCPServer.open("127.0.0.1", 0, &.local_address.port)
    transport = Transport::Resend.new("key")
    transport.endpoint = URI.parse("http://127.0.0.1:#{closed}/")
    expect_raises(Azu::Mail::DeliveryError, "could not be reached") { transport.deliver(message) }.retry?.should be_true

    silent = TCPServer.new("127.0.0.1", 0)
    transport.endpoint = URI.parse("http://127.0.0.1:#{silent.local_address.port}/")
    transport.deadline = 100.milliseconds
    expect_raises(Azu::Mail::DeliveryError, "did not answer in time") { transport.deliver(message) }.retry?.should be_true
    silent.close
  end

  it "is chosen by MAIL_URL" do
    from_url("postmark:token?stream=x").should be_a(Transport::Postmark)
    from_url("resend:re_1").should be_a(Transport::Resend)
    from_url("sendgrid:SG.1").should be_a(Transport::SendGrid)
    with_env(AWS) { from_url("ses:eu-west-1").should be_a(Transport::Ses) }
    from_url("resend:re_1").real?.should be_true
    from_url("resend:re_1").name.should eq("resend")
  end

  it "refuses a MAIL_URL that cannot work, without showing the key" do
    with_env(AWS.merge({"AWS_ACCESS_KEY_ID" => nil} of String => String?)) do
      expect_raises(Azu::Configuration::BootError, /AWS_ACCESS_KEY_ID/) { from_url("ses:eu-west-1") }
    end
    with_env(AWS) { expect_raises(Azu::Configuration::BootError, /region/) { from_url("ses:evil.example.com/") } }
    ["postmark:", "resend:hidden?x=1", "postmark:hidden?steam=x"].each do |url|
      error = expect_raises(Azu::Configuration::BootError, /MAIL_URL/) { from_url(url) }
      error.message.to_s.should_not contain("hidden")
    end
    from_url("postmark:hidden").inspect.should_not contain("hidden")
  end

  it "names the module to require for a provider that is not loaded" do
    build = Transport::SCHEMES.delete("resend").not_nil!
    begin
      error = expect_raises(Azu::Configuration::BootError, %(require "azu/mail/resend")) { from_url("resend:hidden") }
      error.message.to_s.should_not contain("hidden")
    ensure
      Transport::SCHEMES["resend"] = build
    end
  end
end
