require "base64"
require "digest/sha256"
require "../../auth/dpop"
require "../../cloud/http"

module Azu
  module Dev
    module Remote
      # The approval behind a token could not be asked about. Nothing is shown then.
      class Unavailable < Exception
      end

      # What a manager approved, as Authority tells it: who may look, at what, until when.
      record Grant, token : String, subject : String, person : String, scopes : Array(String), ends_at : Time, claims : Hash(String, JSON::Any) do
        OBSERVE = "dashboard:observe"

        # nil unless the token is good, is for this deployment (*audience*), belongs to a key, lets a person observe, and
        # was not given to an agent.
        def self.from(token : String, claims : Hash(String, JSON::Any), audience : String) : Grant?
          return unless a_persons?(claims) && audiences(claims).includes?(audience)
          subject = claims["sub"]?.try(&.as_s?).presence
          ends_at = claims["exp"]?.try(&.as_i64?).try { |seconds| Time.unix(seconds) }
          scopes = claims["scope"]?.try(&.as_s?).try(&.split) || [] of String
          return unless subject && ends_at && ends_at > Clock.now && scopes.includes?(OBSERVE)
          new(token, subject, claims["username"]?.try(&.as_s?).presence || subject, scopes, ends_at, claims)
        end

        # Active, bound to a key, and not used by an agent for somebody.
        private def self.a_persons?(claims : Hash(String, JSON::Any)) : Bool
          claims["active"]?.try(&.as_bool?) == true && claims["act"]?.nil? && !Auth::DPoP.bound_key(claims).nil?
        end

        private def self.audiences(claims : Hash(String, JSON::Any)) : Array(String)
          named = claims["aud"]? || return [] of String
          named.as_a?.try(&.compact_map(&.as_s?)) || [named.as_s?].compact
        end
      end

      # Asks Authority about a token (RFC 7662), and believes the answer for `Configuration::TRUSTED_FOR`: that is how long
      # a revoked session can go on. When Authority does not answer, nobody is let in.
      class Introspection
        KEPT       =     64
        MAX_ANSWER = 65_536

        record Answer, claims : Hash(String, JSON::Any), at : Time::Instant

        @answers = {} of String => Answer
        @lock = Mutex.new

        def initialize(@config : Configuration)
        end

        # What Authority says of the token. Raises `Unavailable`.
        def claims(token : String) : Hash(String, JSON::Any)
          key = Digest::SHA256.hexdigest(token)
          @lock.synchronize do
            now = Clock.instant
            @answers.reject! { |_, answer| now - answer.at >= Configuration::TRUSTED_FOR }
            if kept = @answers[key]?
              return kept.claims
            end
            claims = ask(token)
            @answers.shift if @answers.size >= KEPT
            @answers[key] = Answer.new(claims, now)
            claims
          end
        end

        def forget : Nil
          @lock.synchronize { @answers.clear }
        end

        private def ask(token : String) : Hash(String, JSON::Any)
          credentials = {@config.client_id, @config.client_secret}.map { |part| URI.encode_www_form(part) }.join(':')
          headers = HTTP::Headers{
            "Authorization" => "Basic #{Base64.strict_encode(credentials)}",
            "Content-Type"  => "application/x-www-form-urlencoded",
            "Accept"        => "application/json",
          }
          body = URI::Params.encode({"token" => token, "token_type_hint" => "access_token"})
          headers["Content-Length"] = body.bytesize.to_s
          http = Cloud::Http.new(connect_timeout: 3.seconds, silence: 3.seconds, deadline: 5.seconds)
          http.exec("POST", URI.parse("#{@config.authority}/oauth/introspect"), headers, body) do |response|
            raise Unavailable.new("Authority answered #{response.status_code}") unless response.status_code == 200
            JSON.parse(IO::Sized.new(response.body_io, MAX_ANSWER).gets_to_end).as_h
          end
        rescue ex : Cloud::Unavailable | Cloud::Untrusted | JSON::ParseException | TypeCastError
          raise Unavailable.new("Authority could not be asked (#{ex.class.name})", cause: ex)
        end
      end
    end
  end
end
