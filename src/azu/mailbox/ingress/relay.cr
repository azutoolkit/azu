require "./server"

module Azu
  module Mailbox
    # :nodoc:
    # A mail server of your own: the body is the mail, `X-Original-To` the recipient.
    class RelayIngress < PasswordIngress
      def provider : String
        "relay"
      end

      protected def secret : String?
        Mailbox.config.relay_password
      end

      protected def read(request : HTTP::Request) : Delivery
        unless request.headers["Content-Type"]?.to_s.partition(';').first.strip.downcase == "message/rfc822"
          refuse!(HTTP::Status::UNSUPPORTED_MEDIA_TYPE, "A mail is sent as message/rfc822")
        end
        raw = body(request, 1).getb_to_end
        missing!("the body is empty") if raw.empty?
        Delivery.new(raw, [request.headers["X-Original-To"]?] of String?)
      end
    end

    INGRESSES << {"/relay", RelayIngress.new.as(HTTP::Handler)}
  end
end
