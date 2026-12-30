require "base64"
require "crypto/subtle"
require "json"
require "openssl/hmac"

module Azu
  # :nodoc:
  # HMAC-SHA256 signed tokens, `base64url(payload) "." base64url(signature)`, for one *kind* of use each. The payload is
  # signed, not encrypted: who has the token can read it.
  module SignedToken
    MAX_SIZE = 16 * 1024

    class Invalid < Exception
    end

    # Good until *ttl* has passed, or for as long as the secret stays the same without one.
    def self.sign(kind : String, claims, ttl : Time::Span?, secret : String) : String
      payload = JSON.build do |json|
        json.object do
          json.field "kind", kind
          json.field "exp", (Clock.now + ttl).to_unix if ttl
          json.field "claims", claims
        end
      end
      payload = Base64.urlsafe_encode(payload, padding: false)
      "#{payload}.#{signature(payload, secret)}"
    end

    # The claims of a valid *kind* token; raises `Invalid` otherwise.
    def self.verify(kind : String, token : String, secret : String) : JSON::Any
      raise Invalid.new("token too large") if token.bytesize > MAX_SIZE
      payload, separator, given = token.rpartition('.')
      raise Invalid.new("malformed token") if separator.empty?
      raise Invalid.new("bad signature") unless Crypto::Subtle.constant_time_compare(signature(payload, secret), given)

      envelope = decode(payload)
      raise Invalid.new("wrong token kind") unless envelope["kind"]?.try(&.as_s?) == kind
      if expiry = envelope["exp"]?
        raise Invalid.new("token expired") unless expiry.as_i64?.try { |time| time >= Clock.now.to_unix }
      end
      envelope["claims"]? || raise Invalid.new("token without claims")
    end

    private def self.signature(payload : String, secret : String) : String
      Base64.urlsafe_encode(OpenSSL::HMAC.digest(:sha256, secret, payload), padding: false)
    end

    private def self.decode(payload : String) : JSON::Any
      JSON.parse(Base64.decode_string(payload))
    rescue Base64::Error | JSON::ParseException
      raise Invalid.new("malformed token payload")
    end
  end
end
