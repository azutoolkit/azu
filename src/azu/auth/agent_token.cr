require "digest/sha256"
require "random/secure"

module Azu
  module Auth
    # Tokens an app hands its agents: 32 random bytes behind a prefix that says whose token it is (`vtg_...`), so a
    # leaked one is easy to recognise and to scan for. Keep only `digest(token)`: it is enough to find the agent and
    # useless for calling in. A token this long cannot be guessed, so a plain SHA-256 (no salt, no slow hash) is right.
    #
    # ```
    # token = Azu::Auth::AgentToken.generate("vtg_") # show it once
    # agent.token_digest = Azu::Auth::AgentToken.digest(token)
    # ```
    module AgentToken
      PREFIX = /\A[a-z]{2,8}_\z/
      BODY   = 43 # 32 bytes, URL-safe Base64 without padding

      # A new token with `prefix` (2 to 8 lowercase letters and an underscore).
      def self.generate(prefix : String) : String
        check!(prefix)
        prefix + Random::Secure.urlsafe_base64(32, padding: false)
      end

      # What to store and look the token up by.
      def self.digest(token : String) : String
        Digest::SHA256.hexdigest(token)
      end

      # The last four characters, to tell tokens apart on a settings page.
      def self.hint(token : String) : String
        token.size > 4 ? token[-4..] : ""
      end

      # Whether `text` can be a token with `prefix` at all: saves a lookup for anything else.
      def self.shaped?(text : String, prefix : String) : Bool
        text.size == prefix.size + BODY && text.starts_with?(prefix) &&
          text.each_char.skip(prefix.size).all? { |char| char.ascii_alphanumeric? || char == '-' || char == '_' }
      end

      private def self.check!(prefix : String) : Nil
        return if prefix.matches?(PREFIX)
        raise ArgumentError.new("An agent token prefix is 2 to 8 lowercase letters and an underscore, like \"vtg_\" (got #{prefix.inspect})")
      end
    end
  end
end
