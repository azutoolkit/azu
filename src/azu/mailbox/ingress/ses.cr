require "./server"
require "./topic"

module Azu
  module Mailbox
    # :nodoc:
    # Amazon SES, which gives a mail to a topic of SNS: in the message, or as the name of an object in a bucket. SNS signs
    # what it sends. A message that is sent again does no harm, since a mail is kept once.
    class SesIngress < Ingress
      # SNS sends at most 256 KB, which the JSON around it can make longer.
      MAX_BODY = 1024_u64 * 1024
      BUCKET   = /\A[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]\z/

      def provider : String
        "ses"
      end

      protected def secret : String?
        Mailbox.config.ses_topic
      end

      protected def read(request : HTTP::Request, secret : String) : Delivery
        topic = Topic.parse?(secret) || misconfigured!("MAILBOX_SES_TOPIC is not the ARN of a topic")
        message = message(request)
        unauthorized! unless topic.sent?(message, amazon)
        case message["Type"]
        when "SubscriptionConfirmation" then confirm(topic, message)
        when "Notification"             then deliver(topic, message["Message"])
        else                                 nothing
        end
      end

      private def amazon : Cloud::Amazon
        Mailbox.config.amazon
      end

      # A signed message that brings no mail.
      private def nothing : Delivery
        Delivery.new(Bytes.empty, [] of String?)
      end

      private def message(request : HTTP::Request) : Topic::Message
        fields = JSON.parse(body(request, limit: MAX_BODY)).as_h? || unreadable!
        fields.compact_map { |name, value| (text = value.as_s?) ? {name, text} : nil }.to_h
      rescue JSON::ParseException
        unreadable!
      end

      private def confirm(topic : Topic, message : Topic::Message) : Delivery
        address = topic.address?(message["SubscribeURL"]?.to_s) || unauthorized!
        status, _ = amazon.get(address, Topic::MAX_ANSWER)
        misconfigured!("Amazon did not take the confirmation of the subscription (#{status})") unless status == 200
        Log.info { "Confirmed the subscription of the topic of ses" }
        nothing
      end

      private def deliver(topic : Topic, text : String) : Delivery
        mail = JSON.parse(text)
        return nothing unless mail.as_h? && mail["notificationType"]?.try(&.as_s?) == "Received"
        receipt = mail["receipt"]?
        action = receipt.try(&.dig?("action"))
        raw = action.try(&.dig?("type")).try(&.as_s?) == "S3" ? stored(topic, action) : content(mail)
        Delivery.new(raw, recipients(receipt))
      rescue JSON::ParseException
        # Amazon says in plain text that the topic was set up
        nothing
      end

      private def recipients(receipt : JSON::Any?) : Array(String?)
        list = receipt.try(&.dig?("recipients")).try(&.as_a?)
        found = list ? list.compact_map(&.as_s?).uniq! : [] of String
        found.empty? ? [nil] of String? : found.map(&.as(String?))
      end

      # As it is or in Base64, whichever the action says. Every mail has a colon after the name of a header, and Base64 has
      # none.
      private def content(mail : JSON::Any) : Bytes
        text = mail["content"]?.try(&.as_s?).presence || missing!("the action of the receipt rule has to be SNS or S3")
        return text.to_slice if text.includes?(':')
        Base64.decode(text)
      rescue Base64::Error
        text.to_s.to_slice
      end

      private def stored(topic : Topic, action : JSON::Any?) : Bytes
        bucket, region = bucket(topic)
        named, key = action.try(&.dig?("bucketName")).try(&.as_s?), action.try(&.dig?("objectKey")).try(&.as_s?).presence
        misconfigured!("MAILBOX_SES_BUCKET is not the bucket of the receipt rule") unless named == bucket && key
        status, raw = amazon.object(bucket, key, region, limits.bytes.to_i64)
        return raw if status == 200
        misconfigured!("the bucket answered #{status}#{". Is the key in AWS_ACCESS_KEY_ID allowed to read it (s3:GetObject)?" if status == 403}")
      rescue ArgumentError
        misconfigured!("AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY are needed to read the bucket")
      end

      private def bucket(topic : Topic) : {String, String}
        value = Mailbox.config.ses_bucket.presence || misconfigured!("the mail is in a bucket and MAILBOX_SES_BUCKET is not set")
        name, _, query = value.lchop("s3://").partition('?')
        region = URI::Params.parse(query)["region"]? || topic.region
        return {name, region} if name.matches?(BUCKET) && region.matches?(/\A[a-z0-9-]+\z/)
        misconfigured!("MAILBOX_SES_BUCKET is not the name of a bucket")
      end
    end

    INGRESSES << {"/ses", SesIngress.new.as(HTTP::Handler)}
  end
end
