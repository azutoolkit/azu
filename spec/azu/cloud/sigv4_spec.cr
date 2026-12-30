require "../../spec_helper"
require "../../../src/azu/cloud/sigv4"

private EMPTY = Digest::SHA256.hexdigest("")

# The key, the bucket and the signatures are the ones of AWS's documentation ("Signature Calculations for the
# Authorization Header" and "Authenticating Requests: Using Query Parameters" for S3; the get-vanilla cases of its test suite).
private S3_TIME = Time.utc(2013, 5, 24)

private def s3 : Azu::Cloud::SigV4
  Azu::Cloud::SigV4.new(Azu::Cloud::Credentials.new("AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"), "us-east-1", "s3")
end

private def suite(token : String? = nil) : Azu::Cloud::SigV4
  Azu::Cloud::SigV4.new(Azu::Cloud::Credentials.new("AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", token), "us-east-1", "service")
end

private def signature(signer : Azu::Cloud::SigV4, method : String, url : String, headers = HTTP::Headers.new, payload : String = EMPTY, time : Time = S3_TIME) : String
  signer.sign(method, URI.parse(url), headers, payload, time)["Authorization"].partition("Signature=").last
end

describe Azu::Cloud::SigV4 do
  it "signs S3 requests as AWS's examples" do
    signature(s3, "GET", "https://examplebucket.s3.amazonaws.com/test.txt", HTTP::Headers{"Range" => "bytes=0-9"})
      .should eq("f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    signature(s3, "GET", "https://examplebucket.s3.amazonaws.com/?lifecycle")
      .should eq("fea454ca298b7da1c68078a5d1bdbfbbe0d65c699e0f91ac7a200a0136783543")
    signature(s3, "GET", "https://examplebucket.s3.amazonaws.com/?max-keys=2&prefix=J")
      .should eq("34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7")
    headers = HTTP::Headers{"Date" => "Fri, 24 May 2013 00:00:00 GMT", "x-amz-storage-class" => "REDUCED_REDUNDANCY"}
    signature(s3, "PUT", "https://examplebucket.s3.amazonaws.com/test%24file.text", headers, Digest::SHA256.hexdigest("Welcome to Amazon S3."))
      .should eq("98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd")
  end

  it "signs an S3 address as AWS's example" do
    url = s3.presign("GET", URI.parse("https://examplebucket.s3.amazonaws.com/test.txt"), 1.day, time: S3_TIME)
    url.query_params["X-Amz-Signature"].should eq("aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404")
    url.query_params["X-Amz-Expires"].should eq("86400")
  end

  it "signs for other services as the test suite's get-vanilla" do
    time = Time.utc(2015, 8, 30, 12, 36, 0)
    signature(suite, "GET", "https://example.amazonaws.com/", time: time)
      .should eq("5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
  end

  it "covers the token of a temporary key, and does not sign an earlier Authorization" do
    headers = HTTP::Headers{"Authorization" => "old"}
    suite("session").sign("GET", URI.parse("https://example.amazonaws.com/"), headers, EMPTY, S3_TIME)
    headers["X-Amz-Security-Token"].should eq("session")
    headers["Authorization"].should contain("SignedHeaders=host;x-amz-date;x-amz-security-token,")
    s3_url = Azu::Cloud::SigV4.new(Azu::Cloud::Credentials.new("a", "b", "session/+"), "eu-west-1", "s3").presign("PUT", URI.parse("http://localhost:9000/b/k"), 1.minute)
    s3_url.to_s.should contain("X-Amz-Security-Token=session%2F%2B")
  end

  it "refuses an address that is valid too long, and an empty key" do
    [0.seconds, 8.days].each { |expires| expect_raises(ArgumentError) { s3.presign("GET", URI.parse("https://a.example/x"), expires) } }
    expect_raises(ArgumentError) { Azu::Cloud::Credentials.new("a", " ") }
  end

  it "does not show the secret" do
    Azu::Cloud::Credentials.new("access", "hidden-secret", "hidden-token").inspect.should_not contain("hidden")
    s3.inspect.should_not contain("wJalr")
  end
end
