require "base64"
require "digest/sha256"
require "../../cloud/http"
require "./approvals"

module Azu
  module Dev
    module Remote
      # Approvals an OAuth server gives, such as Authority: its tokens are bound to a key (DPoP), name this deployment in
      # `aud`, and are given out only after somebody approved. It is asked about a token (RFC 7662) and believed for
      # `TRUSTED_FOR`: that is how long a revoked session can go on. When it does not answer, nobody is let in.
      class OAuthApprovals < Approvals
        TRUSTED_FOR = 15.seconds
        KEPT        =     64
        MAX_ANSWER  = 65_536

        record Answer, claims : Hash(String, JSON::Any), at : Time::Instant

        @answers = {} of String => Answer
        @lock = Mutex.new

        # *client_id* and *client_secret* are this app's at the server.
        def initialize(@settings : Configuration, @issuer : String, @client_id : String, @client_secret : String)
        end

        def kind : String
          "oauth"
        end

        def hints : Hash(String, String)
          {"issuer" => @issuer}
        end

        def problem : String?
          return "REMOTE_DASHBOARD_ISSUER must be the https address of the OAuth server" unless Configuration.origin?(@issuer)
          "REMOTE_DASHBOARD_CLIENT_ID and REMOTE_DASHBOARD_CLIENT_SECRET are missing: the app asks #{@issuer} with them whether an approval still stands" if @client_id.empty? || @client_secret.empty?
        end

        # The token must be active, for this deployment, bound to a key, and a person's: one an agent uses is refused.
        def grant(token : String) : Grant?
          claims = claims(token)
          return unless claims["active"]?.try(&.as_bool?) == true && claims["act"]?.nil? && audiences(claims).includes?(@settings.url)
          jkt = claims["cnf"]?.try(&.as_h?).try(&.["jkt"]?).try(&.as_s?)
          subject = claims["sub"]?.try(&.as_s?).presence
          ends_at = claims["exp"]?.try(&.as_i64?).try { |seconds| Time.unix(seconds) }
          return unless jkt && subject && ends_at && ends_at > Clock.now
          scopes = claims["scope"]?.try(&.as_s?).try(&.split) || [] of String
          Grant.new(token, subject, claims["username"]?.try(&.as_s?).presence || subject, scopes, ends_at, jkt, {"issuer" => @issuer})
        end

        def forget : Nil
          @lock.synchronize { @answers.clear }
        end

        # The secret is not for a log.
        def inspect(io : IO) : Nil
          io << "#<Azu::Dev::Remote::OAuthApprovals " << @issuer << '>'
        end

        private def audiences(claims : Hash(String, JSON::Any)) : Array(String)
          named = claims["aud"]? || return [] of String
          named.as_a?.try(&.compact_map(&.as_s?)) || [named.as_s?].compact
        end

        private def claims(token : String) : Hash(String, JSON::Any)
          key = Digest::SHA256.hexdigest(token)
          now = Clock.instant
          @lock.synchronize do
            @answers.reject! { |_, answer| now - answer.at >= TRUSTED_FOR }
            @answers[key]?.try { |kept| return kept.claims }
          end
          claims = ask(token) # without the lock: whoever has an answer does not wait for somebody else's
          @lock.synchronize do
            @answers.shift if @answers.size >= KEPT
            @answers[key] = Answer.new(claims, now)
          end if claims["active"]? == true # a stranger's token takes nobody's place
          claims
        end

        private def ask(token : String) : Hash(String, JSON::Any)
          credentials = {@client_id, @client_secret}.map { |part| URI.encode_www_form(part) }.join(':')
          headers = HTTP::Headers{
            "Authorization" => "Basic #{Base64.strict_encode(credentials)}",
            "Content-Type"  => "application/x-www-form-urlencoded",
            "Accept"        => "application/json",
          }
          body = URI::Params.encode({"token" => token, "token_type_hint" => "access_token"})
          headers["Content-Length"] = body.bytesize.to_s
          http = Cloud::Http.new(connect_timeout: 3.seconds, silence: 3.seconds, deadline: 5.seconds)
          http.exec("POST", URI.parse("#{@issuer}/oauth/introspect"), headers, body) do |response|
            raise Unavailable.new("#{@issuer} answered #{response.status_code}") unless response.status_code == 200
            JSON.parse(IO::Sized.new(response.body_io, MAX_ANSWER).gets_to_end).as_h
          end
        rescue ex : Cloud::Unavailable | Cloud::Untrusted | JSON::ParseException | TypeCastError
          raise Unavailable.new("#{@issuer} could not be asked (#{ex.class.name})", cause: ex)
        end
      end
    end
  end
end
