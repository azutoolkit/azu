require "./server"

module Azu
  module Mailbox
    # :nodoc:
    # Postmark: JSON with the parts of the mail and, when that is switched on, the mail as it came.
    class PostmarkIngress < PasswordIngress
      # Its text, its HTML and its files in Base64 come besides the raw mail.
      FACTOR = 5

      def provider : String
        "postmark"
      end

      protected def secret : String?
        Mailbox.config.postmark_password
      end

      # Postmark does not send a mail again after a 403.
      protected def too_large : HTTP::Status
        HTTP::Status::FORBIDDEN
      end

      protected def read(request : HTTP::Request) : Delivery
        raw = recipient = nil
        pull = JSON::PullParser.new(body(request, FACTOR))
        pull.read_object do |name|
          case name
          when "RawEmail"          then raw = pull.read_string_or_null
          when "OriginalRecipient" then recipient = pull.read_string_or_null
          else                          pull.skip
          end
        end
        missing!(%(tick "Include raw email content in JSON payload" in Postmark's settings of the webhook)) unless raw = raw.presence
        Delivery.new(raw.to_slice, [recipient] of String?)
      rescue JSON::ParseException
        unreadable!
      end
    end

    INGRESSES << {"/postmark", PostmarkIngress.new.as(HTTP::Handler)}
  end
end
