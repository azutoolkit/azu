require "http/request"
require "json"

module Azu
  module Auth
    # DPoP (RFC 9449) on the resource side: a token bound to a key the client holds (`cnf.jkt`) is used with
    # `Authorization: DPoP <token>` and a `DPoP` proof header signed by that key, never as a bearer token.
    #
    # `AuthlyAuthenticator` takes the `DPoP` scheme when it is given `dpop_url:` (the app's public address, which a
    # proof's `htu` names with the request path). With Authly (`azutoolkit/authly` 2.3.0 or later) loaded, the
    # proof is checked by `Authly::DPoP.verify_resource_request`; otherwise pass a `dpop_verifier`. Both
    # `AuthlyAuthenticator` and `JWTAuthenticator` refuse a key-bound token sent with the `Bearer` scheme.
    #
    # With `Authly.config.require_dpop_nonce` (Authly 2.3.5 or later) a proof must also carry a nonce this server
    # gave out: a proof without one is refused with `use_dpop_nonce`, and the answer to a verified
    # key-bound token has the next nonce in `DPoP-Nonce`.
    module DPoP
      SCHEME = "DPoP"

      # Checks a request's proof for `token` and its verified claims; raises to refuse it.
      alias Verifier = Proc(HTTP::Request, String, Hash(String, JSON::Any), Nil)

      # What the challenge names when Authly cannot say which algorithms it accepts.
      DEFAULT_ALGORITHMS = %w[ES256 EdDSA]

      # The thumbprint of the key the token is bound to (`cnf.jkt`), nil for a bearer token.
      def self.bound_key(claims : Hash(String, JSON::Any)) : String?
        claims["cnf"]?.try(&.as_h?).try(&.["jkt"]?).try(&.as_s?)
      end

      # The proof check Authly provides, for an app at `base_url`. Raises `ArgumentError` when Authly is not
      # loaded or has no DPoP support (before 2.3.0): pass a `dpop_verifier` then.
      def self.authly_verifier(base_url : String) : Verifier
        {% if @top_level.has_constant?("Authly") %}
          {% if Authly.has_constant?("DPoP") %}
            return ->(request : HTTP::Request, token : String, claims : Hash(String, JSON::Any)) do
              Authly::DPoP.verify_resource_request(request, token, claims, Authly::DPoP.request_url(request, base_url))
              nil
            end
          {% end %}
        {% end %}
        raise ArgumentError.new("dpop_url: needs azutoolkit/authly 2.3.0 or later (Authly::DPoP), or a dpop_verifier")
      end

      # The algorithms a proof may be signed with, for the `algs` of a challenge.
      def self.algorithms : Array(String)
        {% if @top_level.has_constant?("Authly") %}
          {% if Authly.has_constant?("DPoP") %}
            return Authly.config.dpop_signing_algorithms
          {% end %}
        {% end %}
        DEFAULT_ALGORITHMS
      end

      # Puts the nonce for the client's next proof in the response's `DPoP-Nonce` (RFC 9449 section 9), when Authly
      # has nonces and `require_dpop_nonce` is on.
      def self.offer_nonce(context : HTTP::Server::Context) : Nil
        {% if @top_level.has_constant?("Authly") %}
          {% if Authly.has_constant?("DPoP") %}
            {% if Authly::DPoP.has_constant?("NonceRequired") %}
              Authly::DPoP.offer_nonce(context)
            {% end %}
          {% end %}
        {% end %}
      end

      # Whether a verifier refused the proof only for want of a current nonce, so the client should retry with the
      # one `offer_nonce` gave it.
      def self.nonce_required?(error : Exception) : Bool
        {% if @top_level.has_constant?("Authly") %}
          {% if Authly.has_constant?("DPoP") %}
            {% if Authly::DPoP.has_constant?("NonceRequired") %}
              return error.is_a?(Authly::DPoP::NonceRequired)
            {% end %}
          {% end %}
        {% end %}
        false
      end

      # The `WWW-Authenticate` value of a refused proof (RFC 9449 sections 7.1 and 9).
      def self.challenge(realm : String, error : String = "invalid_dpop_proof") : String
        %(DPoP realm="#{realm}", error="#{error}", algs="#{algorithms.join(' ')}")
      end
    end
  end
end
