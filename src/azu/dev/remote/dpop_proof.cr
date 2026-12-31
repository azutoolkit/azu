require "base64"
require "digest/sha256"
require "json"
require "../../clock"
require "./ed25519"

module Azu
  module Dev
    module Remote
      # Checks the proof of a request (RFC 9449) by the session's key, which is always an Ed25519 one. For the tokens of an
      # app use `Auth::DPoP.authly_verifier`, which knows the other algorithms and nonces.
      class Proofs
        # How far the client's clock may be from this one, and so how long a proof is good.
        WINDOW   = 60.seconds
        MAX_SIZE = 4096
        MAX_JTI  =  128
        # Proofs remembered so that none is used twice; more in one window are refused.
        KEPT      = 20_000
        KEPT_KEYS =     32

        # A proof whose signature is good: by the key with the thumbprint *jkt*, for the request it came with.
        record Proof, jkt : String, jti : String, until_time : Time

        class Refused < Exception
        end

        HEADER = "DPoP"

        @seen = {} of String => Time
        # By the `x` of a JWK. A new one takes the place of the one that came first.
        @keys = {} of String => Ed25519::PublicKey
        @lock = Mutex.new

        # *base_url* is what a proof's `htu` names in front of the path.
        def initialize(@base_url : String)
        end

        # The proof of *request*, which carries *token*. Raises `Refused` unless there is one, for both, by the key it names. Whose
        # key that is, and whether the proof was used before, `use` asks.
        def read(request : HTTP::Request, token : String) : Proof
          header, payload, signature, signed = parts(request.headers.get?(HEADER))
          x = key_of(header)
          raise Refused.new("the signature is wrong") unless signed?(x, signed.to_slice, signature)
          raise Refused.new("it is for another request") unless payload["htm"]? == request.method && payload["htu"]? == "#{@base_url}#{request.path}"
          raise Refused.new("it is for another token") unless payload["ath"]? == encode(Digest::SHA256.digest(token))
          jti = payload["jti"]?.try(&.as_s?).presence
          raise Refused.new("it has no jti") unless jti && jti.bytesize <= MAX_JTI
          # it is good until its own window is over, also when it was made in the future
          Proof.new(self.class.thumbprint(x), jti, made(payload) + WINDOW)
        end

        # Raises `Refused` unless *proof* is by the key with the thumbprint *jkt*, and is used for the first time.
        def use(proof : Proof, jkt : String) : Nil
          raise Refused.new("it is by another key") unless proof.jkt == jkt
          now = Clock.now
          @lock.synchronize do
            @seen.reject! { |_, until_time| until_time < now } if @seen.size >= KEPT
            raise Refused.new("it was used before") if @seen.has_key?(proof.jti) || @seen.size >= KEPT
            @seen[proof.jti] = proof.until_time
          end
        end

        # The thumbprint (RFC 7638) of an Ed25519 key with this `x`.
        def self.thumbprint(x : String) : String
          Base64.urlsafe_encode(Digest::SHA256.digest(%({"crv":"Ed25519","kty":"OKP","x":"#{x}"})), padding: false)
        end

        private def parts(values : Array(String)?) : {JSON::Any, JSON::Any, Bytes, String}
          proof = values.try(&.first?) if values.try(&.size) == 1
          raise Refused.new("one DPoP header is needed") unless proof && proof.bytesize <= MAX_SIZE
          fields = proof.split('.')
          raise Refused.new("it is not a JWT") unless fields.size == 3
          {object(fields[0]), object(fields[1]), decode(fields[2]), "#{fields[0]}.#{fields[1]}"}
        end

        private def key_of(header : JSON::Any) : String
          raise Refused.new("it is not a DPoP proof") unless header["typ"]? == "dpop+jwt" && header["alg"]? == "EdDSA"
          jwk = header["jwk"]?.try(&.as_h?) || raise Refused.new("it has no key")
          x = jwk["x"]?.try(&.as_s?)
          raise Refused.new("its key is not one") unless x && jwk["kty"]? == "OKP" && jwk["crv"]? == "Ed25519"
          x
        end

        private def signed?(x : String, message : Bytes, signature : Bytes) : Bool
          bytes = decode(x)
          @lock.synchronize do
            key = @keys.delete(x)
            if key.nil? && @keys.size >= KEPT_KEYS
              key = @keys.shift[1]
              key.bytes = bytes
            end
            key ||= Ed25519::PublicKey.new(bytes)
            @keys[x] = key # the last one used is the last to go
            key.signed?(message, signature)
          end
        rescue ArgumentError
          raise Refused.new("its key is not one")
        end

        private def made(payload : JSON::Any) : Time
          made = payload["iat"]?.try(&.as_i64?).try { |seconds| Time.unix(seconds) }
          raise Refused.new("it is too old, or a clock is wrong") unless made && (Clock.now - made).abs <= WINDOW
          made
        rescue ArgumentError | OverflowError
          raise Refused.new("it has no time")
        end

        private def object(text : String) : JSON::Any
          value = JSON.parse(String.new(decode(text)))
          value.as_h? ? value : raise Refused.new("it is not a JWT")
        rescue JSON::ParseException
          raise Refused.new("it is not a JWT")
        end

        private def decode(text : String) : Bytes
          raise Refused.new("it is not a JWT") unless text.matches?(/\A[A-Za-z0-9_-]+\z/)
          Base64.decode(text)
        rescue Base64::Error
          raise Refused.new("it is not a JWT")
        end

        private def encode(bytes : Bytes | StaticArray) : String
          Base64.urlsafe_encode(bytes, padding: false)
        end
      end
    end
  end
end
