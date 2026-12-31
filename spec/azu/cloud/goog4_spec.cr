require "../../spec_helper"
require "../../../src/azu/cloud/goog4"

private def openssl(args : Array(String), input : String? = nil) : String
  output = IO::Memory.new
  Process.run("openssl", args, input: input ? IO::Memory.new(input) : Process::Redirect::Close, output: output).success?.should be_true
  output.to_s
end

private def key : String
  openssl(%w[genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048])
end

describe Azu::Cloud::RSA::Certificate do
  it "accepts what openssl signs with its key, and nothing else" do
    path = File.tempname("key", ".pem")
    pem = openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=spec", "-keyout", path])
    certificate = Azu::Cloud::RSA::Certificate.new(pem)
    {"SHA1" => "-sha1", "SHA256" => "-sha256"}.each do |digest, option|
      signature = openssl(["dgst", option, "-sign", path], "text").to_slice
      certificate.signed?("text", signature, digest).should be_true
      certificate.signed?("texts", signature, digest).should be_false
      certificate.signed?("text", signature, digest == "SHA1" ? "SHA256" : "SHA1").should be_false
      {Bytes.empty, signature[1..], signature + Bytes[0], Bytes.new(256)}.each { |other| certificate.signed?("text", other, digest).should be_false }
    end
    certificate.signed?("text", Bytes.new(256), "NONE").should be_false
    LibCrypto.err_get_error.should eq(0) # nothing left for the next connection to trip over
  ensure
    path.try { |file| File.delete?(file) }
  end

  it "refuses what is not a certificate" do
    ["", "<html>", "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----", "-----BEGIN CERTIFICATE-----\nA\n-----END CERTIFICATE-----"].each do |text|
      expect_raises(ArgumentError, "not a PEM certificate") { Azu::Cloud::RSA::Certificate.new(text) }
    end
  end
end

describe Azu::Cloud::RSA::PrivateKey do
  it "signs what openssl verifies, with a key in either PEM form" do
    pem = key
    {pem, openssl(%w[rsa -traditional], pem)}.each do |form|
      signature = Azu::Cloud::RSA::PrivateKey.new(form).sign("text")
      files = {public: openssl(%w[pkey -pubout], form), signature: signature}.map { |name, content| File.tempfile(name.to_s, &.write(content.to_slice)).path }
      openssl(["dgst", "-sha256", "-verify", files[0], "-signature", files[1]], "text").should contain("Verified OK")
      files.each { |path| File.delete(path) }
    end
  end

  it "refuses what is not a key, an encrypted one included" do
    ["", "hunter2", "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----", "-----BEGIN PRIVATE KEY-----\nA\n-----END PRIVATE KEY-----",
     openssl(%w[pkcs8 -topk8 -passout pass:x], key)].each do |pem|
      error = expect_raises(ArgumentError, "not an unencrypted PEM key") { Azu::Cloud::RSA::PrivateKey.new(pem) }
      error.message.to_s.should_not contain("hunter2")
    end
  end
end

describe Azu::Cloud::Goog4 do
  # The text to sign is the one of Google's conformance test "Simple GET"; its signature is made with a key Google
  # publishes, which was tried by hand: a private key, even a public one, is not kept here.
  it "signs an address as Google's example" do
    account = Recorder.new
    url = Azu::Cloud::Goog4.new(account).presign("GET", URI.parse("https://storage.googleapis.com/test-bucket/test-object"), 10.seconds, time: Time.utc(2019, 2, 1, 9))
    account.signed.should eq("GOOG4-RSA-SHA256\n20190201T090000Z\n20190201/auto/storage/goog4_request\n00e2fb794ea93d7adb703edaebdd509821fcc7d4f1a79ac5c8d2b394df109320")
    url.query_params["X-Goog-Credential"].should eq("test-iam-credentials@dummy-project-id.iam.gserviceaccount.com/20190201/auto/storage/goog4_request")
    url.query_params["X-Goog-Signature"].should eq("00ff")
  end

  it "reads the file Google gives for an account, and does not show it" do
    account = Azu::Cloud::GoogleAccount.from_json({type: "service_account", client_email: "a@b.example", private_key: key}.to_json)
    account.email.should eq("a@b.example")
    account.inspect.should eq("#<Azu::Cloud::GoogleAccount>")
    ["", "[]", "{}", %({"client_email":1})].each { |json| expect_raises(ArgumentError, "service account key") { Azu::Cloud::GoogleAccount.from_json(json) } }
  end
end

private class Recorder < Azu::Cloud::GoogleAccount
  getter signed = ""

  def initialize
    super("test-iam-credentials@dummy-project-id.iam.gserviceaccount.com", key)
  end

  def sign(text : String) : Bytes
    @signed = text
    Bytes[0, 255]
  end
end
