require "../spec_helper"

describe Azu::SignedToken do
  it "is good for one kind and one secret" do
    token = Azu::SignedToken.sign("a", {id: 1}, nil, "secret")
    Azu::SignedToken.verify("a", token, "secret")["id"].should eq(1)
    expect_raises(Azu::SignedToken::Invalid, "kind") { Azu::SignedToken.verify("b", token, "secret") }
    expect_raises(Azu::SignedToken::Invalid, "signature") { Azu::SignedToken.verify("a", token, "other") }
  end

  it "expires only when it was given a time" do
    with_fake_clock do |clock|
      lasting = Azu::SignedToken.sign("a", 1, nil, "secret")
      passing = Azu::SignedToken.sign("a", 1, 1.minute, "secret")
      clock.advance(61.seconds)
      Azu::SignedToken.verify("a", lasting, "secret").should eq(1)
      expect_raises(Azu::SignedToken::Invalid, "expired") { Azu::SignedToken.verify("a", passing, "secret") }
    end
  end

  it "writes the tokens Spark always wrote" do
    with_fake_clock do
      expiry = (Azu::Clock.now + 1.hour).to_unix
      token = Azu::Spark::Token.sign("join", JSON.parse(%({"a":1})), 1.hour, "secret")
      Base64.decode_string(token.split('.').first).should eq(%({"kind":"join","exp":#{expiry},"claims":{"a":1}}))
    end
  end
end
