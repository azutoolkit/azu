require "./app"

# Amazon, as far as mail comes from there: a topic with a key and a certificate of its own, and a server that has the
# certificate, takes confirmations and gives objects of a bucket to who signs for them.
class FakeAmazon < Azu::Cloud::Amazon
  TOPIC = "arn:aws:sns:eu-west-1:123456789012:mail"
  HOST  = "https://sns.eu-west-1.amazonaws.com"
  CERT  = "#{HOST}/SimpleNotificationService-0123.pem"

  @@identity : {String, String}?

  # The files of the key and its certificate, made once.
  def self.identity : {String, String}
    @@identity ||= {File.tempname("sns", ".key"), File.tempname("sns", ".pem")}.tap do |key, cert|
      openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=sns.amazonaws.com", "-keyout", key, "-out", cert])
      at_exit { {key, cert}.each { |path| File.delete?(path) } }
    end
  end

  def self.openssl(args : Array(String), input : String = "") : Bytes
    output = IO::Memory.new
    Process.run("openssl", args, input: IO::Memory.new(input), output: output).success?.should be_true
    output.to_slice
  end

  # What was asked for, by the address the app meant.
  getter asked = [] of String
  # Answered instead of the next answers.
  getter failures = Deque(Int32).new
  getter objects = {} of String => String
  property redirect : String?

  def initialize
    super()
    @server = HTTP::Server.new { |context| answer(context) }
    @port = @server.bind_tcp("127.0.0.1", 0).port
    spawn { @server.listen }
    Fiber.yield
  end

  def close : Nil
    @server.close
  end

  def get(uri : URI, limit : Int64, headers : HTTP::Headers = HTTP::Headers.new) : {Int32, Bytes}
    @asked << uri.to_s
    super(URI.parse("http://127.0.0.1:#{@port}#{uri.request_target}"), limit, headers)
  end

  private def answer(context) : Nil
    request, response = context.request, context.response
    if status = @failures.shift?
      response.status_code = status
    elsif target = redirect
      response.status_code = 302
      response.headers["Location"] = target
    elsif request.path.ends_with?(".pem")
      response.print File.read(FakeAmazon.identity[1])
    elsif object = @objects[request.path.lchop('/')]?
      authorized = request.headers["Authorization"]?.to_s.includes?("Credential=AKID/") && request.headers["Authorization"].includes?("/eu-west-1/s3/")
      return response.status_code = 403 unless authorized
      response.write object.to_slice
    elsif request.path != "/"
      response.status_code = 404
    end
  end

  # A message of the topic, signed as SNS signs it. *forge* changes it afterwards.
  def self.message(type : String, message : String, version : String = "1", more = {} of String => String, forge = {} of String => String?) : String
    fields = {"Type" => type, "MessageId" => "m-1", "TopicArn" => TOPIC, "Message" => message, "Timestamp" => "2026-12-30T12:00:00.000Z"}.merge(more)
    text = %w[Message MessageId Subject SubscribeURL Timestamp Token TopicArn Type].join { |name| (value = fields[name]?) ? "#{name}\n#{value}\n" : "" }
    signature = openssl(["dgst", version == "1" ? "-sha1" : "-sha256", "-sign", identity[0]], text)
    signed = {} of String => String?
    signed.merge!(fields)
    signed.merge!({"SignatureVersion" => version, "Signature" => Base64.strict_encode(signature), "SigningCertURL" => CERT})
    signed.merge!(forge).compact.to_json
  end

  def self.mail(content : String?, recipients = ["a@example.org"], action = {type: "SNS"}) : String
    {notificationType: "Received", mail: {destination: ["other@example.org"]}, receipt: {recipients: recipients, action: action}, content: content}.to_json
  end
end
