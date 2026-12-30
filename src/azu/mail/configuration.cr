module Azu
  module Mail
    # `config.mail`: where mail goes and who it is from.
    #
    # | Variable | Meaning |
    # |---|---|
    # | `MAIL_URL` | `smtp://user:password@host:587`, `smtps://...`, `log:`, `file:tmp/mails`, `memory:`, or a provider's API: `postmark:TOKEN`, `resend:KEY`, `sendgrid:KEY`, `ses:REGION` (each a `require` of its own) |
    # | `MAIL_FROM` | the default sender, `noreply@example.com` or `App <noreply@example.com>` |
    # | `MAIL_QUEUE` | the JoobQ queue `deliver_later` uses (`mail`) |
    #
    # Without `MAIL_URL` mail is kept in memory in the test environment and written to the log elsewhere;
    # a strict environment (production, staging) then refuses to boot.
    class Configuration
      property from : Address? = Env.fetch?("MAIL_FROM").try { |value| Address.parse(value) }
      property queue : String = Env.fetch("MAIL_QUEUE", "mail")
      setter transport : Transport?

      def from=(value : String) : Address
        @from = Address.parse(value)
      end

      def transport : Transport
        @transport ||= Configuration.transport_from(Env.fetch?("MAIL_URL"), from)
      end

      # A process that runs specs: `CRYSTAL_ENV=test`, or `pipeline`, the name CI gives the same thing.
      def self.test_process? : Bool
        Env.environment.in?("test", "pipeline")
      end

      def self.transport_from(url : String?, from : Address? = nil) : Transport
        case url
        when nil       then Configuration.test_process? ? Transport::Memory.new : Transport::Log.new
        when "log:"    then Transport::Log.new
        when "memory:" then Transport::Memory.new
        else                other_transport(url, from)
        end
      rescue ex : ArgumentError | URI::Error
        raise Azu::Configuration::BootError.new("MAIL_URL: #{ex.message}")
      end

      private def self.other_transport(url : String, from : Address?) : Transport
        scheme, _, rest = url.partition(':')
        return Transport::File.new(rest.lchop("//")) if scheme == "file"
        if build = Transport::SCHEMES[scheme]?
          return build.call(rest, from)
        end
        raise ArgumentError.new(%(add `require "azu/mail/#{scheme}"` to use #{scheme}:)) if Transport::OPTIONAL.includes?(scheme)
        Transport::Smtp.from_url(url, helo: helo_name(from))
      end

      # The name the SMTP client greets with: the domain it sends for.
      def self.helo_name(from : Address?) : String
        domain = from.try(&.email.rpartition('@').last.downcase)
        domain && domain.matches?(/\A[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?\z/) ? domain : "localhost"
      end

      # What must hold before the server binds: in a strict environment mail has to leave the process.
      def check_boot!(strict : Bool) : Nil
        return unless strict
        return if transport.real?
        raise Azu::Configuration::BootError.new("Mail is not delivered: the #{transport.name} transport only records it. Set MAIL_URL (smtp://user:password@host:587) or config.mail.transport")
      end
    end
  end

  class Configuration
    getter mail : Mail::Configuration = Mail::Configuration.new

    # Adds mail to the boot checks. A test process (`CRYSTAL_ENV=test` or `pipeline`) is exempt whatever `env` a spec gave
    # this configuration: its mail is meant to stay in memory.
    def check_boot : Nil
      previous_def
      mail.check_boot!(strict_environment? && !Mail::Configuration.test_process?)
    end
  end
end
