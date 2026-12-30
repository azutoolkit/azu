# Queued mail: `require "azu/mail/joobq"` after `azu/mail` and `azu/joobq`.
#
#   JoobQ.configure do
#     queue Azu::CONFIG.mail.queue, 2, Azu::Mail::DeliveryJob
#   end
#
#   UserMailer.new.welcome(user).deliver_later
#
# The message (bodies and attachments included) is stored in the job, so the worker needs no template
# and sends exactly what was rendered. `deliver_later` follows `Azu::Jobs.enqueue_later`: inside a request
# the job is enqueued once the response is a success.
require "./mail"
require "../joobq/joobq"

module Azu
  module Mail
    # JoobQ describes a job's fields with `json_schema`, which it gives only to types that include
    # JSON::Serializable after joobq is loaded: when `azu/mail` came first, the message types lack it.
    class Message
      extend ::JSON::Schema
    end

    struct Attachment
      extend ::JSON::Schema
    end

    struct Address
      extend ::JSON::Schema
    end

    struct DeliveryJob
      include ::JoobQ::Job
      include ::Azu::Jobs::Traced

      getter message : Message

      def initialize(@message : Message, queue : String = Mail.config.queue)
        @queue = queue
      end

      # A refusal that cannot succeed later (a 5xx answer, an invalid message) is logged and dropped; anything
      # else is raised, so JoobQ retries it.
      def perform
        message.deliver
      rescue ex : DeliveryError
        raise ex if ex.retry?
        Log.error { "Mail dropped (#{message.origin}): #{ex.message}" }
      rescue ex : InvalidMessage | InvalidAddress
        Log.error { "Mail dropped (#{message.origin}): #{ex.message}" }
      end
    end

    class Message
      # Enqueues the delivery. Returns true when the job waits for the request's response, false when it was
      # enqueued at once (see `Azu::Jobs.enqueue_later`). *in* sends it that much later: `deliver_later(in: 5.minutes)`.
      def deliver_later(queue : String = Mail.config.queue, *, in delay : Time::Span? = nil) : Bool
        self.from ||= Mail.config.from
        validate!
        ::Azu::Jobs.enqueue_later(DeliveryJob.new(self, queue), in: delay)
      end
    end
  end
end
