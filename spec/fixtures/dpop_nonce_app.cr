# An app behind `Handler::Authentication` whose Authly has DPoP nonces, for spec/azu/auth/dpop_spec.cr. It is a program of
# its own: a stand-in `Authly` in the suite would change what every other spec sees. Prints one line per request.
# With `-Dwithout_nonces` its Authly is one from before nonces (2.3.0 to 2.3.4).
require "../../src/azu"

module Authly
  class_getter config = Config.new

  class Config
    property dpop_signing_algorithms = %w[ES256]
  end

  record Claims, payload : Hash(String, JSON::Any)

  module DPoP
    class InvalidProof < Exception
    end

    def self.request_url(request, base_url) : String
      base_url + request.path
    end

    {% unless flag?(:without_nonces) %}
      class NonceRequired < InvalidProof
      end

      def self.offer_nonce(context) : Nil
        context.response.headers["DPoP-Nonce"] = "nonce-2"
      end
    {% end %}

    def self.verify_resource_request(request, token, claims, url) : Nil
      case request.headers["DPoP"]?
      when "with nonce-1" then nil
      when "without"      then raise {{ flag?(:without_nonces) ? "InvalidProof".id : "NonceRequired".id }}.new("nonce")
      else                     raise InvalidProof.new("bad")
      end
    end
  end
end

class HTTP::Server::Context
  property authly_claims : Authly::Claims?
end

class TokenVerifier
  def verify(token : String) : Hash(String, JSON::Any)
    JSON.parse(token == "bound" ? %({"sub":"u","cnf":{"jkt":"k"}}) : %({"sub":"u"})).as_h
  end
end

handler = Azu::Handler::Authentication.new(Azu::Auth::AuthlyAuthenticator.new(TokenVerifier.new, realm: "api", dpop_url: "https://api.example.com"))
handler.next = ->(context : HTTP::Server::Context) { context.response.print "ok" }

{ {"DPoP bound", "without"}, {"DPoP bound", "with nonce-1"}, {"DPoP bound", "stolen"}, {"Bearer plain", ""} }.each do |authorization, proof|
  headers = HTTP::Headers{"Authorization" => authorization, "DPoP" => proof, "Accept" => "application/json"}
  response = HTTP::Server::Response.new(IO::Memory.new)
  handler.call(HTTP::Server::Context.new(HTTP::Request.new("GET", "/orders", headers), response))
  puts "#{response.status_code} nonce=#{response.headers["DPoP-Nonce"]?} #{response.headers["WWW-Authenticate"]?}".strip
end
