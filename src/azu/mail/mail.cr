require "../../azu"
require "./address"
require "./message"
require "./transport"
require "./smtp"
require "./configuration"
require "./mailer"
require "./preview"

module Azu
  # Email: opt in with `require "azu/mail"`. `require "azu"` alone does not load it.
  #
  # * `Azu::Mailer`: an application's emails, rendered from Jinja templates;
  # * `Azu::Mail::Message`: one email, `deliver`ed through `config.mail.transport`
  #   (`Transport::Smtp`, `Transport::Log`, `Transport::Memory`);
  # * with JoobQ, `require "azu/mail/joobq"` adds `deliver_later`.
  #
  # See docs/reference/api/mail.md.
  module Mail
    Log = ::Log.for("azu.mail")

    class Error < Exception
    end

    # An address that cannot be written into a message safely.
    class InvalidAddress < Error
    end

    # A message that cannot be sent as it is (no sender, no recipient, no body, a header with a line break).
    class InvalidMessage < Error
    end

    # The transport did not hand the message over. `retry?`: a temporary refusal or a network failure.
    class DeliveryError < Error
      getter? retry : Bool

      def initialize(message : String, @retry : Bool = false)
        super(message)
      end
    end

    def self.config : Configuration
      Azu.current_config.mail
    end

    # Sends *message* and reports the outcome to `Instrumentation.on_mail` (names and counts, never an
    # address or a body).
    def self.deliver(message : Message, transport : Transport = config.transport) : Nil
      message.from ||= config.from
      message.validate!
      started = Clock.instant
      begin
        transport.deliver(message)
      rescue ex
        report(message, transport, started, ex)
        raise ex
      end
      report(message, transport, started, nil)
    end

    # What the `Memory` transport holds: every message "sent" in the test environment.
    def self.deliveries : Array(Message)
      config.transport.as?(Transport::Memory).try(&.messages) || [] of Message
    end

    def self.clear_deliveries : Nil
      config.transport.as?(Transport::Memory).try(&.clear)
    end

    private def self.report(message : Message, transport : Transport, started : Time::Instant, error : Exception?) : Nil
      return unless Instrumentation.mail?
      Instrumentation.report_mail(Instrumentation::MailEvent.new(
        origin: message.origin || "Azu::Mail::Message",
        transport: transport.name,
        recipients: message.recipients.size,
        delivered: error.nil?,
        error: error.try(&.class.name),
        duration: Clock.instant - started,
      ))
    end
  end
end
