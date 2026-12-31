module Azu
  module Mailbox
    # | Variable | Turns on |
    # |---|---|
    # | `MAILBOX_RELAY_PASSWORD` | `/relay`, for a mail server of your own |
    # | `MAILBOX_POSTMARK_PASSWORD` | `/postmark` |
    # | `MAILBOX_SENDGRID_PASSWORD` | `/sendgrid` |
    # | `MAILBOX_MAILGUN_SIGNING_KEY` | `/mailgun/mime` |
    # | `MAILBOX_SES_TOPIC` | `/ses`, for Amazon SES: the ARN of the SNS topic |
    class Configuration
      MIN_PASSWORD = 20

      property relay_password : String? = Env.fetch?("MAILBOX_RELAY_PASSWORD")
      property postmark_password : String? = Env.fetch?("MAILBOX_POSTMARK_PASSWORD")
      property sendgrid_password : String? = Env.fetch?("MAILBOX_SENDGRID_PASSWORD")
      property mailgun_signing_key : String? = Env.fetch?("MAILBOX_MAILGUN_SIGNING_KEY")

      property ses_topic : String? = Env.fetch?("MAILBOX_SES_TOPIC")

      # The bucket SES puts mails in: its name, or `s3://name?region=eu-west-1` when it is not in the topic's region.
      property ses_bucket : String? = Env.fetch?("MAILBOX_SES_BUCKET")

      # :nodoc:
      property amazon : Cloud::Amazon { Cloud::Amazon.new }

      # Which tokens of Mailgun were used. With several processes: `Azu::Mailbox::Replays::Redis.new(Azu::Redis.acquire)`.
      property replays : Replays = Replays::Memory.new

      # :nodoc:
      property ingress : App?

      # What must hold before the server binds when `Mailbox.app` is used: the topic is one and, in a strict environment,
      # somebody may send mail and nobody can guess how.
      def check_boot!(strict : Bool) : Nil
        return unless ingress
        if (topic = ses_topic.presence) && Topic.parse?(topic).nil?
          raise Azu::Configuration::BootError.new("MAILBOX_SES_TOPIC is not the ARN of a topic: arn:aws:sns:eu-west-1:123456789012:mail")
        end
        return unless strict
        passwords = {"MAILBOX_RELAY_PASSWORD" => relay_password, "MAILBOX_POSTMARK_PASSWORD" => postmark_password,
                     "MAILBOX_SENDGRID_PASSWORD" => sendgrid_password}
        if short = passwords.find { |_, value| value && value.size < MIN_PASSWORD }
          raise Azu::Configuration::BootError.new("#{short[0]} is too short: use #{MIN_PASSWORD} characters or more")
        end
        return if [mailgun_signing_key, ses_topic, *passwords.values].any?(&.presence)
        raise Azu::Configuration::BootError.new("Azu::Mailbox.app takes mail from nobody: set #{passwords.keys.join(", ")}, MAILBOX_MAILGUN_SIGNING_KEY or MAILBOX_SES_TOPIC")
      end

      # Without the secrets.
      def inspect(io : IO) : Nil
        io << "#<Azu::Mailbox::Configuration>"
      end
    end
  end

  class Configuration
    # Adds the mailbox to the boot checks. A process that runs specs is exempt whatever `env` a spec gave this configuration.
    def check_boot : Nil
      previous_def
      mailbox.check_boot!(strict_environment? && !Mail::Configuration.test_process?)
    end
  end
end
