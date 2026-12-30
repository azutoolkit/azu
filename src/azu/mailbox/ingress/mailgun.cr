require "openssl/hmac"
require "./form"
require "./server"

module Azu
  module Mailbox
    # :nodoc:
    # A route of Mailgun that forwards to an address ending in "mime": a form with the mail, signed. The signature is one
    # of the time and a token and leaves out the mail, so a token is good for one mail and a few minutes.
    class MailgunIngress < Ingress
      FIELDS = {"body-mime", "recipient", "timestamp", "token", "signature"}
      # Three characters for a byte in a urlencoded form
      FACTOR = 3
      # How far the clocks may be apart, and how long a request may take.
      AGE = 5.minutes

      def provider : String
        "mailgun"
      end

      protected def secret : String?
        Mailbox.config.mailgun_signing_key
      end

      # Mailgun does not send a mail again after a 406.
      protected def too_large : HTTP::Status
        HTTP::Status::NOT_ACCEPTABLE
      end

      protected def read(request : HTTP::Request, secret : String) : Delivery
        fields = Form.read(body(request, FACTOR), request.headers["Content-Type"]?, FIELDS, limits.bytes.to_i64) || unreadable!
        unauthorized! unless signed?(fields, secret)
        raw = fields["body-mime"]?.presence || missing!("the address in Mailgun's route has to be the one that ends in /mime")
        recipient = fields["recipient"]?.to_s
        # A mail that is refused for good would use up nothing
        raise TooLarge.new("The mail is too large") if raw.bytesize > limits.bytes
        unauthorized! unless Mailbox.config.replays.fresh?(fields["token"], Digest::SHA256.hexdigest("#{recipient}\0#{raw}"))
        Delivery.new(raw.to_slice, recipients(recipient))
      end

      private def signed?(fields : Hash(String, String), secret : String) : Bool
        timestamp, token, signature = fields["timestamp"]?, fields["token"]?, fields["signature"]?
        return false unless timestamp && token && signature
        expected = OpenSSL::HMAC.hexdigest(:sha256, secret, timestamp + token)
        Crypto::Subtle.constant_time_compare(expected, signature) && recent?(timestamp)
      end

      private def recent?(timestamp : String) : Bool
        seconds = timestamp.to_i64? || return false
        (Clock.now.to_unix - seconds).abs <= AGE.total_seconds
      end

      private def recipients(value : String) : Array(String?)
        found = value.split(',').compact_map(&.strip.presence).uniq!
        found.empty? ? [nil] of String? : found.map(&.as(String?))
      end
    end

    INGRESSES << {"/mailgun/mime", MailgunIngress.new.as(HTTP::Handler)}
  end
end
