require "json"
require "../signed_token"
require "./errors"

module Azu
  module Spark
    # HMAC-SHA256 signed, expiring tokens (`SignedToken`).
    #
    # Join tokens (kind `join`) travel in the rendered page and authorise a WebSocket to mount
    # one view with fixed props and session claims. Snapshot tokens (kind `snapshot`) carry the
    # persisted state of a view so it can survive a reconnect. The payload is signed, not
    # encrypted: never put secrets in it.
    module Token
      MAX_SIZE = SignedToken::MAX_SIZE

      def self.sign(kind : String, claims : JSON::Any, ttl : Time::Span, secret : String = Spark.config.secret) : String
        SignedToken.sign(kind, claims, ttl, secret)
      end

      # Returns the claims of a valid *kind* token, raising `InvalidToken` otherwise.
      def self.verify(kind : String, token : String, secret : String = Spark.config.secret) : JSON::Any
        SignedToken.verify(kind, token, secret)
      rescue ex : SignedToken::Invalid
        raise InvalidToken.new(ex.message)
      end
    end
  end
end
