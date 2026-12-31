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
        KEPT = 20_000

        class Refused < Exception
        end

        HEADER = "DPoP"

        @seen = {} of String => Time
        # By thumbprint, for as long as the process runs: `Ed25519::PublicKey` cannot be given back, and each was approved.
        @keys = {} of String => Ed25519::PublicKey
        @lock = Mutex.new

        # *base_url* is what a proof's `htu` names in front of the path.
        def initialize(@base_url : String)
        end

        # Raises `Refused` unless the request has one proof for itself and *token*, by the key with the thumbprint *jkt*.
        def check(request : HTTP::Request, token : String, jkt : String) : Nil
          header, payload, signature, signed = parts(request.headers.get?(HEADER))
          key = key_of(header, jkt)
          raise Refused.new("the signature is wrong") unless key.signed?(signed.to_slice, signature)
          raise Refused.new("it is for another request") unless payload["htm"]? == request.method && payload["htu"]? == "#{@base_url}#{request.path}"
          raise Refused.new("it is for another token") unless payload["ath"]? == encode(Digest::SHA256.digest(token))
          once(payload)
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

        # Only the key the token belongs to, so that a stranger's never gets as far as OpenSSL.
        private def key_of(header : JSON::Any, jkt : String) : Ed25519::PublicKey
          raise Refused.new("it is not a DPoP proof") unless header["typ"]? == "dpop+jwt" && header["alg"]? == "EdDSA"
          jwk = header["jwk"]?.try(&.as_h?) || raise Refused.new("it has no key")
          x = jwk["x"]?.try(&.as_s?)
          known = x && jwk["kty"]? == "OKP" && jwk["crv"]? == "Ed25519" && self.class.thumbprint(x) == jkt
          raise Refused.new("it is by another key") unless x && known
          @lock.synchronize { @keys[jkt] ||= Ed25519::PublicKey.new(decode(x)) }
        rescue ArgumentError
          raise Refused.new("its key is not one")
        end

        private def once(payload : JSON::Any) : Nil
          now = Clock.now
          made = payload["iat"]?.try(&.as_i64?).try { |seconds| Time.unix(seconds) }
          raise Refused.new("it is too old, or a clock is wrong") unless made && (now - made).abs <= WINDOW
          jti = payload["jti"]?.try(&.as_s?).presence
          raise Refused.new("it has no jti") unless jti && jti.bytesize <= MAX_JTI
          @lock.synchronize do
            @seen.reject! { |_, until_time| until_time < now } if @seen.size >= KEPT
            raise Refused.new("it was used before") if @seen.has_key?(jti) || @seen.size >= KEPT
            # it is good until its own window is over, also when it was made in the future
            @seen[jti] = made + WINDOW
          end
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
