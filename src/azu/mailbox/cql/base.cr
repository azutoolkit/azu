module Azu
  module Mailbox
    # What your app does with a mail. Subclass it, and name the class in `Mailbox.routing`:
    #
    # ```
    # class SupportMailbox < Azu::Mailbox::Base
    #   before_processing :known_sender
    #
    #   def process : Nil
    #     Ticket.create!(title: mail.subject, body: mail.text || "")
    #   end
    #
    #   private def known_sender
    #     bounced! unless mail.from.try { |sender| User.exists?(email: sender.email) }
    #   end
    # end
    # ```
    #
    # What `process` raises marks the mail as failed, and a job tries again: do things that may happen once in a
    # transaction.
    abstract class Base
      getter inbound_email : InboundEmail

      # Whether `bounced!` or `bounce_with` was called.
      getter? bounced = false

      def initialize(@inbound_email : InboundEmail)
      end

      # What the message says.
      def mail : Mail
        inbound_email.mail
      end

      abstract def process : Nil

      # Names methods to call, in order, before `process`. Those of the parent class come first. After a bounce neither the
      # rest of them nor `process` is called.
      macro before_processing(*steps)
        protected def azu_before_processing : Nil
          {% if @type.methods.any? { |method| method.name == "azu_before_processing" } %} previous_def {% else %} super {% end %}
          {% for step in steps %}
            return if bounced?
            {{ step.id }}
          {% end %}
        end
      end

      # :nodoc:
      protected def azu_before_processing : Nil
      end

      # :nodoc:
      def handle : Status
        azu_before_processing
        process unless bounced?
        bounced? ? Status::Bounced : Status::Delivered
      end

      # Turns the mail down without an answer.
      protected def bounced! : Nil
        @bounced = true
      end

      # Turns the mail down with *message* as the answer. An automatic mail gets none, or two programs could answer each
      # other for ever. Anyone can write any sender: say nothing in *message* that this address may not know.
      protected def bounce_with(message : ::Azu::Mail::Message) : Nil
        answer(message) unless mail.automatic?
        bounced!
      end

      private def answer(message : ::Azu::Mail::Message) : Nil
        message.headers["Auto-Submitted"] = "auto-replied"
        if (id = mail.message_id) && id.matches?(/\A[\x21-\x7e]+\z/)
          message.headers["In-Reply-To"] = message.headers["References"] = "<#{id}>"
        end
        message.deliver
      rescue ex : ::Azu::Mail::DeliveryError
        raise ex if ex.retry?
        dropped(ex)
      rescue ex : ::Azu::Mail::InvalidMessage | ::Azu::Mail::InvalidAddress
        dropped(ex)
      end

      private def dropped(ex : Exception) : Nil
        Log.error { "The answer to inbound mail #{inbound_email.id} can not be sent: #{ex.class.name}" }
      end
    end
  end
end
