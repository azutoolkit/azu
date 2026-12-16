module Azu
  module Inertia
    # Where validation errors wait between the refused request and the page the browser is sent back to.
    # An app with a session can keep them there: subclass and set `config.inertia.flash`.
    abstract class Flash
      # Keeps *errors* (a JSON object) for this browser's next page.
      abstract def write(context : HTTP::Server::Context, errors : String) : Nil

      # The errors kept for this request, removing them. Nil when there are none.
      abstract def take(context : HTTP::Server::Context) : String?

      # The default: a signed cookie that lives for a minute. It needs no session, only a secret every node
      # shares (`INERTIA_SECRET`).
      class Cookie < Flash
        NAME      = "azu_inertia_errors"
        MAX_BYTES = 3000

        def initialize(@secret : Proc(String), @lifetime : Time::Span = 1.minute)
        end

        def write(context : HTTP::Server::Context, errors : String) : Nil
          payload = Base64.urlsafe_encode("#{(Clock.now + @lifetime).to_unix}:#{errors}", padding: false)
          # A cookie that does not fit is not sent at all: the page then shows no errors, never half of them.
          return if payload.bytesize > MAX_BYTES
          context.response.cookies << cookie(context, "#{payload}.#{sign(payload)}", @lifetime)
        end

        def take(context : HTTP::Server::Context) : String?
          value = context.request.cookies[NAME]?.try(&.value)
          return unless value
          context.response.cookies << cookie(context, "", Time::Span.zero)
          payload, _, signature = value.rpartition('.')
          return unless Crypto::Subtle.constant_time_compare(sign(payload), signature)
          expires, _, errors = Base64.decode_string(payload).partition(':')
          errors if expires.to_i64?.try { |deadline| deadline >= Clock.now.to_unix }
        rescue Base64::Error
          nil
        end

        private def sign(payload : String) : String
          OpenSSL::HMAC.hexdigest(:sha256, @secret.call, "azu-inertia-errors:#{payload}")
        end

        private def cookie(context : HTTP::Server::Context, value : String, lifetime : Time::Span) : HTTP::Cookie
          HTTP::Cookie.new(NAME, value, path: "/", max_age: lifetime, http_only: true,
            secure: Azu.current_config.tls?, samesite: HTTP::Cookie::SameSite::Lax)
        end
      end
    end
  end
end
