require "./form"
require "./server"

module Azu
  module Mailbox
    # :nodoc:
    # SendGrid's Inbound Parse: a form with the mail and, as JSON, its envelope.
    class SendgridIngress < PasswordIngress
      FIELDS = {"email", "envelope"}
      # Three characters for a byte in a urlencoded form
      FACTOR = 3

      def provider : String
        "sendgrid"
      end

      protected def secret : String?
        Mailbox.config.sendgrid_password
      end

      protected def read(request : HTTP::Request) : Delivery
        fields = Form.read(body(request, FACTOR), request.headers["Content-Type"]?, FIELDS, limits.bytes.to_i64) || unreadable!
        raw = fields["email"]?.presence || missing!(%(tick "POST the raw, full MIME message" in SendGrid's settings of Inbound Parse))
        Delivery.new(raw.to_slice, recipients(fields["envelope"]?))
      end

      # A mail whose envelope cannot be read is still a mail.
      private def recipients(envelope : String?) : Array(String?)
        list = JSON.parse(envelope || "null").as_h?.try(&.["to"]?).try(&.as_a?)
        found = list ? list.compact_map(&.as_s?).uniq! : [] of String
        found.empty? ? [nil] of String? : found.map(&.as(String?))
      rescue JSON::ParseException
        [nil] of String?
      end
    end

    INGRESSES << {"/sendgrid", SendgridIngress.new.as(HTTP::Handler)}
  end
end
