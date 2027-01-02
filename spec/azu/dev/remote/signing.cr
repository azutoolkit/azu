require "../../../../src/azu/cloud/rsa"
require "../../../../src/azu/dev/remote/remote"

# An Ed25519 key that signs as `ssh-keygen -Y sign`, a hardware key and the client's session key do.
class SigningKey
  @[Link("crypto")]
  lib Lib
    fun EVP_DigestSignInit_ex(context : LibCrypto::EVP_MD_CTX, key_context : Void**, digest : LibC::Char*, library : Void*, properties : LibC::Char*, key : Void*, params : Void*) : LibC::Int
    fun EVP_DigestSign(context : LibCrypto::EVP_MD_CTX, signature : UInt8*, size : LibC::SizeT*, data : UInt8*, length : LibC::SizeT) : LibC::Int
    fun EVP_PKEY_get_octet_string_param(key : Void*, name : LibC::Char*, buffer : UInt8*, size : LibC::SizeT, written : LibC::SizeT*) : LibC::Int
  end

  getter bytes : Bytes
  getter? hardware : Bool
  @key : Void*

  def initialize(@hardware = false)
    der = "302e020100300506032b657004220420".hexbytes + Random::Secure.random_bytes(32)
    start = der.to_unsafe
    @key = Azu::Cloud::RSA::Lib.d2i_AutoPrivateKey(nil, pointerof(start), der.size)
    @bytes = Bytes.new(32)
    Lib.EVP_PKEY_get_octet_string_param(@key, "pub", @bytes, 32, out _).should eq 1
  end

  def kind : String
    hardware? ? Azu::Dev::Remote::SSHKey::HARDWARE : Azu::Dev::Remote::SSHKey::PLAIN
  end

  def blob : Bytes
    hardware? ? strings(kind, @bytes, "ssh:") : strings(kind, @bytes)
  end

  # A line of a `.pub` file.
  def line : String
    "#{kind} #{Base64.strict_encode(blob)} someone@laptop"
  end

  def fingerprint : String
    Azu::Dev::Remote::SSHKey.parse(line).fingerprint
  end

  def sign(message : Bytes) : Bytes
    context = LibCrypto.evp_md_ctx_new
    Lib.EVP_DigestSignInit_ex(context, nil, nil, nil, nil, @key, nil).should eq 1
    signature = Bytes.new(64)
    size = LibC::SizeT.new(64)
    Lib.EVP_DigestSign(context, signature, pointerof(size), message, message.size).should eq 1
    LibCrypto.evp_md_ctx_free(context)
    signature
  end

  def ssh_signature(message : String, namespace : String, touched = true, hash = "sha512") : Bytes
    digest = (hash == "sha256" ? Digest::SHA256.digest(message) : Digest::SHA512.digest(message)).to_slice.dup
    data = "SSHSIG".to_slice + strings(namespace, "", hash, digest)
    signature =
      if hardware?
        after = Bytes[touched ? 1 : 0, 0, 0, 0, 7]
        strings(kind, sign(Digest::SHA256.digest("ssh:").to_slice + after + Digest::SHA256.digest(data).to_slice)) + after
      else
        strings(kind, sign(data))
      end
    "SSHSIG".to_slice + Bytes[0, 0, 0, 1] + strings(blob, namespace, "", hash, signature)
  end

  # Thumbprint and proof of a session key.
  def jkt : String
    Azu::Dev::Remote::Proofs.thumbprint(encode(@bytes))
  end

  def proof(method : String, url : String, token : String, at : Time = Azu::Clock.now, jti = Random::Secure.hex(8), header = {typ: "dpop+jwt", alg: "EdDSA"}, **claims) : String
    head = header.merge({jwk: {kty: "OKP", crv: "Ed25519", x: encode(@bytes)}})
    body = {htm: method, htu: url, iat: at.to_unix, jti: jti, ath: encode(Digest::SHA256.digest(token).to_slice)}.merge(claims)
    signed = "#{encode(head.to_json.to_slice)}.#{encode(body.to_json.to_slice)}"
    "#{signed}.#{encode(sign(signed.to_slice))}"
  end

  def encode(bytes : Bytes) : String
    Base64.urlsafe_encode(bytes, padding: false)
  end

  private def strings(*parts) : Bytes
    io = IO::Memory.new
    parts.each do |part|
      io.write_bytes(part.to_slice.size.to_u32, IO::ByteFormat::BigEndian)
      io.write(part.to_slice)
    end
    io.to_slice
  end
end

# Ana asks, Sam approves: what the two commands of the CLI make.
class SignedPair
  TARGET = "https://ledger-production.example.com"

  getter ana = SigningKey.new
  getter sam : SigningKey
  getter session = SigningKey.new

  def initialize(hardware = false)
    @sam = SigningKey.new(hardware)
  end

  def approval(at : Time = Azu::Clock.now, minutes = 60, **changes) : String
    {v: 1, url: TARGET, person: "ana", key: ana.fingerprint, scope: "dashboard:observe", reason: "Checkout answers 500", ticket: "OPS-7",
     minutes: minutes, asked_at: (at - 1.minute).to_unix, approver: "sam", approved_at: at.to_unix, ends_at: (at + minutes.minutes).to_unix}.merge(changes).to_json
  end

  def token(document : String = approval, by : SigningKey = sam, connects : SigningKey = ana, url = TARGET, touched = true, key : SigningKey = session,
            namespaces = {"azu-dashboard-approval", "azu-dashboard-session"}, about : String = document) : String
    opened = {v: 1, url: url, approval: Digest::SHA256.hexdigest(about), jkt: key.jkt}.to_json
    {document.to_slice, by.ssh_signature(document, namespaces[0], touched), opened.to_slice, connects.ssh_signature(opened, namespaces[1])}
      .join('.') { |part| Base64.urlsafe_encode(part, padding: false) }
  end

  # What Ana signs where nobody has to approve.
  def entry(at : Time = Azu::Clock.now, minutes = 60, **changes) : String
    {v: 1, url: TARGET, reason: "Checkout answers 500", ticket: "OPS-7", minutes: minutes, entered_at: at.to_unix,
     ends_at: (at + minutes.minutes).to_unix, jkt: session.jkt}.merge(changes).to_json
  end

  def entry_token(document : String = entry, by : SigningKey = ana, touched = true, namespace = "azu-dashboard-entry") : String
    {document.to_slice, by.ssh_signature(document, namespace, touched)}.join('.') { |part| Base64.urlsafe_encode(part, padding: false) }
  end

  # An entry for edit mode.
  def edit_entry(minutes = 30, **changes) : String
    entry(**{v: 2, scope: "dashboard:observe dashboard:edit", minutes: minutes}.merge(changes))
  end

  # The signature under a change, as the client sends it.
  def signature(document : String, by : SigningKey = ana, touched = true, namespace = "azu-dashboard-change") : String
    Base64.urlsafe_encode(by.ssh_signature(document, namespace, touched), padding: false)
  end

  def revocation(token : String, by : SigningKey = sam, url = TARGET) : String
    id = Digest::SHA256.hexdigest(Base64.decode(token.split('.')[0]))
    document = {v: 1, url: url, approval: id}.to_json
    {document.to_slice, by.ssh_signature(document, "azu-dashboard-revocation")}.join('.') { |part| Base64.urlsafe_encode(part, padding: false) }
  end
end
