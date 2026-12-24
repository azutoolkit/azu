require "../../spec_helper"

module DPoPAuthSpec
  extend self

  BOUND   = %({"sub":"user-7","scope":"orders:read","cnf":{"jkt":"key-1"}})
  UNBOUND = %({"sub":"user-7","scope":"orders:read"})
  AGENT   = %({"sub":"user-7","scope":"orders:read","cnf":{"jkt":"key-1"},"act":{"sub":"agent:reviewer"}})

  # Knows three tokens: one bound to the key "key-1", one bound to none, and one an agent holds for a person.
  class Verifier
    def verify(token : String) : Hash(String, JSON::Any)?
      case token
      when "bound"   then JSON.parse(BOUND).as_h
      when "unbound" then JSON.parse(UNBOUND).as_h
      when "agent"   then JSON.parse(AGENT).as_h
      end
    end
  end

  # Takes a proof named "good-proof" for the token's key, as Authly would take a valid one.
  CHECK = ->(request : HTTP::Request, _token : String, claims : Hash(String, JSON::Any)) do
    raise "bad proof" unless request.headers["DPoP"]? == "good-proof" && Azu::Auth::DPoP.bound_key(claims) == "key-1"
    nil
  end

  def authenticator(dpop : Bool = true) : Azu::Auth::AuthlyAuthenticator(Verifier)
    if dpop
      Azu::Auth::AuthlyAuthenticator.new(Verifier.new, realm: "api", dpop_url: "https://api.example.com", dpop_verifier: CHECK)
    else
      Azu::Auth::AuthlyAuthenticator.new(Verifier.new, realm: "api")
    end
  end

  def context(authorization : String, proof : String? = nil) : HTTP::Server::Context
    headers = HTTP::Headers{"Authorization" => authorization}
    proof.try { |value| headers["DPoP"] = value }
    HTTP::Server::Context.new(HTTP::Request.new("GET", "/orders", headers), HTTP::Server::Response.new(IO::Memory.new))
  end

  def refusal(authenticator, context) : Azu::Response::AuthenticationError
    expect_raises(Azu::Response::AuthenticationError) { authenticator.authenticate(context) }
  end

  # What spec/fixtures/dpop_nonce_app.cr prints, one line per request.
  def nonce_app(flags : Array(String) = [] of String) : Array(String)
    root = File.expand_path("../../..", __DIR__)
    output, errors = IO::Memory.new, IO::Memory.new
    status = Process.run("crystal", ["run", "--no-color"] + flags + ["spec/fixtures/dpop_nonce_app.cr"], output: output, error: errors, chdir: root)
    fail errors.to_s unless status.success?
    output.to_s.lines.select(/nonce=/)
  end

  def hs256(payload : String, secret : String) : String
    encode = ->(data : String | Bytes) { Base64.urlsafe_encode(data, padding: false) }
    input = "#{encode.call(%({"alg":"HS256","typ":"JWT"}))}.#{encode.call(payload)}"
    "#{input}.#{encode.call(OpenSSL::HMAC.digest(:sha256, secret, input))}"
  end
end

describe Azu::Auth::DPoP do
  it "reads the key a token is bound to" do
    Azu::Auth::DPoP.bound_key(JSON.parse(DPoPAuthSpec::BOUND).as_h).should eq "key-1"
    Azu::Auth::DPoP.bound_key(JSON.parse(DPoPAuthSpec::UNBOUND).as_h).should be_nil
  end

  it "needs Authly's DPoP support, or a verifier, for dpop_url" do
    expect_raises(ArgumentError, /dpop_verifier/) do
      Azu::Auth::AuthlyAuthenticator.new(DPoPAuthSpec::Verifier.new, dpop_url: "https://api.example.com")
    end
  end
end

describe "Azu::Auth::AuthlyAuthenticator with DPoP" do
  it "takes a key-bound token with the DPoP scheme and a proof by its key" do
    principal = DPoPAuthSpec.authenticator.authenticate(DPoPAuthSpec.context("DPoP bound", "good-proof")).not_nil!
    principal.id.should eq "user-7"
    principal.auth_scheme.should eq :dpop
  end

  it "still makes an agent of a token with an act claim" do
    principal = DPoPAuthSpec.authenticator.authenticate(DPoPAuthSpec.context("DPoP agent", "good-proof")).not_nil!
    principal.agent?.should be_true
    principal.auth_scheme.should eq :dpop
  end

  it "refuses a bad proof with a DPoP challenge" do
    error = DPoPAuthSpec.refusal(DPoPAuthSpec.authenticator, DPoPAuthSpec.context("DPoP bound", "stolen-proof"))
    error.code.should eq "invalid_dpop_proof"
    error.www_authenticate.should eq %(DPoP realm="api", error="invalid_dpop_proof", algs="ES256 EdDSA")
    DPoPAuthSpec.refusal(DPoPAuthSpec.authenticator, DPoPAuthSpec.context("DPoP bound")).code.should eq "invalid_dpop_proof"
  end

  it "asks for a nonce, and hands one out, when Authly wants proofs to carry it" do
    DPoPAuthSpec.nonce_app.should eq [
      %(401 nonce=nonce-2 DPoP realm="api", error="use_dpop_nonce", algs="ES256"),
      "200 nonce=nonce-2",
      %(401 nonce=nonce-2 DPoP realm="api", error="invalid_dpop_proof", algs="ES256"),
      "200 nonce=",
    ]
  end

  it "answers as before with an Authly that has no nonces" do
    refused = %(401 nonce= DPoP realm="api", error="invalid_dpop_proof", algs="ES256")
    DPoPAuthSpec.nonce_app(["-Dwithout_nonces"]).should eq [refused, "200 nonce=", refused, "200 nonce="]
  end

  it "gives no nonce with a verifier of its own and no Authly" do
    context = DPoPAuthSpec.context("DPoP bound", "good-proof")
    DPoPAuthSpec.authenticator.authenticate(context)
    context.response.headers.has_key?("DPoP-Nonce").should be_false
    Azu::Auth::DPoP.nonce_required?(Exception.new("nonce")).should be_false
  end

  it "refuses a key-bound token sent as a bearer token, with DPoP on or off" do
    {DPoPAuthSpec.authenticator, DPoPAuthSpec.authenticator(dpop: false)}.each do |authenticator|
      error = DPoPAuthSpec.refusal(authenticator, DPoPAuthSpec.context("Bearer bound"))
      error.code.should eq "invalid_token"
      error.www_authenticate.should eq %(Bearer realm="api", error="invalid_token")
    end
  end

  it "refuses a bearer token sent with the DPoP scheme" do
    DPoPAuthSpec.refusal(DPoPAuthSpec.authenticator, DPoPAuthSpec.context("DPoP unbound", "good-proof")).code.should eq "invalid_token"
  end

  it "takes bearer tokens as before" do
    principal = DPoPAuthSpec.authenticator.authenticate(DPoPAuthSpec.context("Bearer unbound")).not_nil!
    principal.auth_scheme.should eq :bearer
  end

  it "sees no credentials in the DPoP scheme without dpop_url" do
    DPoPAuthSpec.authenticator(dpop: false).authenticate(DPoPAuthSpec.context("DPoP bound", "good-proof")).should be_nil
  end
end

describe "Azu::Auth::JWTAuthenticator and DPoP" do
  it "refuses a key-bound token, which is never a bearer token" do
    secret = "a-test-secret-of-some-length"
    authenticator = Azu::Auth::JWTAuthenticator.new(secret)
    exp = Time.utc.to_unix + 60
    bound = DPoPAuthSpec.hs256(%({"sub":"user-7","exp":#{exp},"cnf":{"jkt":"key-1"}}), secret)
    unbound = DPoPAuthSpec.hs256(%({"sub":"user-7","exp":#{exp}}), secret)

    authenticator.authenticate(DPoPAuthSpec.context("Bearer #{unbound}")).not_nil!.id.should eq "user-7"
    expect_raises(Azu::Response::AuthenticationError) do
      authenticator.authenticate(DPoPAuthSpec.context("Bearer #{bound}"))
    end
  end
end
