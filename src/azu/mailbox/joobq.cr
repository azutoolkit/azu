# Mail processed by jobs: `require "azu/mailbox/joobq"` after `azu/mailbox/cql` and `azu/joobq`. Each mail that is kept is
# then queued by itself, once the app has routes.
#
#   JoobQ.configure do
#     queue Azu::CONFIG.mailbox.queue, 2, Azu::Mailbox::RoutingJob
#     scheduler do
#       every 5.minutes, Azu::Mailbox::SweepJob
#       every 1.day, Azu::Mailbox::IncinerationJob
#     end
#   end
require "./cql"
require "../joobq/joobq"

module Azu
  module Mailbox
    class Configuration
      # The queue of `RoutingJob`.
      property queue : String = "mailbox"
    end

    # Does what `InboundEmail#route` does. When the mailbox raises, JoobQ tries again.
    struct RoutingJob
      include ::JoobQ::Job
      include ::Azu::Jobs::Traced

      getter email_id : Int64

      def initialize(@email_id : Int64, queue : String = Mailbox.config.queue)
        @queue = queue
      end

      def perform
        InboundEmail.find?(email_id).try(&.route)
      end
    end

    # Queues the mails whose job got lost: Redis was down when they came, or the worker died. Runs in the scheduler.
    struct SweepJob
      include ::JoobQ::Job

      def initialize
      end

      def perform
        count = 0
        InboundEmail.each_waiting { |email| count += 1 if email.route_later }
        Log.info { "#{count} inbound mails were queued again" } if count > 0
      end
    end

    # Deletes finished mails after `config.mailbox.keep_for`. Runs in the scheduler.
    struct IncinerationJob
      include ::JoobQ::Job

      def initialize
      end

      def perform
        count = InboundEmail.incinerate
        Log.info { "#{count} old inbound mails were deleted" } if count > 0
      end
    end

    class InboundEmail
      # Has a job do what `route` does, once the transaction around this commits. Without the queue's Redis the mail waits for
      # `SweepJob`, and the answer is false; inside a transaction it is always true.
      def route_later : Bool
        job = RoutingJob.new(id!)
        queued = true
        self.class.schema.on_commit { queued = Mailbox.enqueue(job) }
        queued
      end

      # :nodoc:
      # Without routes the mail stays pending, for a process that has some.
      def arrived : Nil
        route_later unless Mailbox.config.router.routes.empty?
      end
    end

    self.queued = true

    # :nodoc:
    def self.enqueue(job : ::JoobQ::Job) : Bool
      ::JoobQ.enqueue(job)
      true
    rescue ex
      Log.error { "A #{job.class.name} could not be queued: #{ex.class.name}" }
      false
    end
  end
end
