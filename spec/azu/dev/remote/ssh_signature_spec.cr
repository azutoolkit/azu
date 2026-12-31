require "../../../spec_helper"
require "./signing"

private alias Remote = Azu::Dev::Remote

private def vector(name : String) : String
  File.read(File.join(__DIR__, "../../../fixtures/sshsig", name))
end

private def signature(name : String) : Remote::SSHSignature
  Remote::SSHSignature.new(Base64.decode(vector(name).lines.reject(&.starts_with?("-----")).join))
end

describe Azu::Dev::Remote::SSHSignature do
  {"ed25519", "ed25519_sk"}.each do |name|
    it "reads and checks what OpenSSH signed with a key of #{name}" do
      key = Remote::SSHKey.parse(vector("#{name}.pub"))
      signature = signature("#{name}.sig")
      signature.signs?(vector("signed-data"), "unittest", key).should be_true
      signature.touched?.should eq name.ends_with?("sk")

      signature.signs?(vector("signed-data") + " ", "unittest", key).should be_false
      signature.signs?(vector("signed-data"), "git", key).should be_false
      signature.signs?(vector("signed-data"), "unittest", Remote::SSHKey.parse(SigningKey.new.line)).should be_false
    end
  end

  it "takes the word of a hardware key about the touch only as the key signed it" do
    key = SigningKey.new(hardware: true)
    listed = Remote::SSHKey.parse(key.line)
    untouched = key.ssh_signature("text", "spec", touched: false)
    signature = Remote::SSHSignature.new(untouched)
    {signature.signs?("text", "spec", listed), signature.touched?}.should eq({true, false})

    forged = untouched.dup
    forged[-5] = 1_u8
    signature = Remote::SSHSignature.new(forged)
    {signature.signs?("text", "spec", listed), signature.touched?}.should eq({false, true})
  end

  it "knows both digests OpenSSH offers, and no other" do
    key = SigningKey.new
    listed = Remote::SSHKey.parse(key.line)
    Remote::SSHSignature.new(key.ssh_signature("text", "spec", hash: "sha256")).signs?("text", "spec", listed).should be_true
    Remote::SSHSignature.new(key.ssh_signature("text", "spec", hash: "md5")).signs?("text", "spec", listed).should be_false
  end

  it "prints the fingerprint as ssh-keygen does" do
    # ssh-keygen -l -f spec/fixtures/sshsig/ed25519.pub
    Remote::SSHKey.parse(vector("ed25519.pub")).fingerprint.should eq "SHA256:ZxTZQ/K7JZpz0mHqWqdmYCUcq3MAtnu9TYA66TCBkxM"
  end

  it "refuses other kinds of keys, and lines that are none" do
    {"ssh-rsa AAAAB3NzaC1yc2E= x", "ssh-ed25519", "ssh-ed25519 AAAA", "ssh-ed25519 %%%", "", SigningKey.new.line.sub("ssh-ed25519", Remote::SSHKey::HARDWARE)}.each do |line|
      expect_raises(ArgumentError) { Remote::SSHKey.parse(line) }
    end
  end

  # Whatever arrives, the answer is a refusal and never another exception.
  it "refuses what is cut short or changed" do
    seed = ENV["AZU_FUZZ_SEED"]?.try(&.to_u64) || Random::Secure.rand(UInt64)
    random = Random.new(seed)
    key = SigningKey.new(hardware: true)
    listed = Remote::SSHKey.parse(key.line)
    good = key.ssh_signature("text", "spec")
    good.size.times { |size| expect_raises(ArgumentError) { Remote::SSHSignature.new(good[0, size]) } }
    3000.times do
      changed = good.dup
      changed[random.rand(changed.size)] ^= random.rand(1..255).to_u8
      begin
        Remote::SSHSignature.new(changed).signs?("text", "spec", listed).should be_false
      rescue ArgumentError
      end
    end
    expect_raises(ArgumentError) { Remote::SSHSignature.new(good + Bytes[0]) }
  rescue ex : Spec::AssertionFailed
    raise "AZU_FUZZ_SEED=#{seed}: #{ex.message}"
  end
end

describe Azu::Dev::Remote::Proofs do
  url = "https://ledger.example.com/web-1"

  request = ->(proof : String?) do
    headers = HTTP::Headers.new
    proof.try { |value| headers["DPoP"] = value }
    HTTP::Request.new("GET", "/dev-dashboard?tab=sql", headers)
  end

  check = ->(proofs : Remote::Proofs, proof : String?, key : SigningKey) { proofs.use(proofs.read(request.call(proof), "token"), key.jkt) }

  it "takes a proof for this request, once" do
    key = SigningKey.new
    proofs = Remote::Proofs.new(url)
    proof = key.proof("GET", "#{url}/dev-dashboard", "token")
    check.call(proofs, proof, key)
    expect_raises(Remote::Proofs::Refused, /used before/) { check.call(proofs, proof, key) }
    check.call(proofs, key.proof("GET", "#{url}/dev-dashboard", "token"), key)
  end

  it "refuses every other proof" do
    key = SigningKey.new
    here = "#{url}/dev-dashboard"
    good = key.proof("GET", here, "token")
    head, body, signature = good.split('.')
    {
      nil                                                                         => /one DPoP header/,
      "x"                                                                         => /not a JWT/,
      "#{head}.#{body}.#{key.encode(Bytes.new(64))}"                              => /signature/,
      "#{head}.#{key.encode(%({"htm":"GET"}).to_slice)}.#{signature}"             => /signature/,
      SigningKey.new.proof("GET", here, "token")                                  => /another key/,
      key.proof("POST", here, "token")                                            => /another request/,
      key.proof("GET", "https://ledger.example.com/web-2/dev-dashboard", "token") => /another request/,
      key.proof("GET", here, "another")                                           => /another token/,
      key.proof("GET", here, "token", at: 61.seconds.ago)                         => /too old/,
      key.proof("GET", here, "token", at: 62.seconds.from_now)                    => /too old/,
      key.proof("GET", here, "token", jti: "")                                    => /jti/,
      key.proof("GET", here, "token", header: {typ: "JWT", alg: "EdDSA"})         => /not a DPoP proof/,
      key.proof("GET", here, "token", header: {typ: "dpop+jwt", alg: "none"})     => /not a DPoP proof/,
      "#{head}.#{body}.#{signature}" + "a" * Remote::Proofs::MAX_SIZE             => /one DPoP header/,
    }.each do |proof, message|
      expect_raises(Remote::Proofs::Refused, message) { check.call(Remote::Proofs.new(url), proof, key) }
    end
  end

  it "checks the proofs of more keys than it keeps" do
    keys = Array.new(Remote::Proofs::KEPT_KEYS + 5) { SigningKey.new }
    proofs = Remote::Proofs.new(url)
    2.times { keys.each { |key| check.call(proofs, key.proof("GET", "#{url}/dev-dashboard", "token"), key) } }
    # a key that took another's place answers for itself only
    wrong = keys.last.proof("GET", "#{url}/dev-dashboard", "token").split('.')
    wrong[2] = keys.first.proof("GET", "#{url}/dev-dashboard", "token").split('.')[2]
    expect_raises(Remote::Proofs::Refused, /signature/) { check.call(proofs, wrong.join('.'), keys.last) }
  end

  it "refuses a proof again for as long as its time would be good" do
    with_fake_clock do |clock|
      key = SigningKey.new
      proofs = Remote::Proofs.new(url)
      proof = key.proof("GET", "#{url}/dev-dashboard", "token", at: Azu::Clock.now + 60.seconds)
      check.call(proofs, proof, key)
      clock.advance(119.seconds)
      expect_raises(Remote::Proofs::Refused, /used before/) { check.call(proofs, proof, key) }
      clock.advance(2.seconds)
      expect_raises(Remote::Proofs::Refused, /too old/) { check.call(proofs, proof, key) }
    end
  end
end
