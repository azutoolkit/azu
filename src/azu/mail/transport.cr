module Azu
  module Mail
    # Where a message goes. `deliver` returns once the message is handed over and raises
    # `DeliveryError` when it was not (`retry?` says whether trying again can help).
    abstract class Transport
      abstract def deliver(message : Message) : Nil

      # The name in logs and telemetry.
      def name : String
        self.class.name.split("::").last.downcase
      end

      # Whether messages leave the process. `Configuration#check_boot` refuses a strict environment
      # (production, staging) whose transport does not.
      def real? : Bool
        true
      end

      # The transports a module of its own adds, by the scheme `MAIL_URL` names them with.
      SCHEMES = {} of String => Proc(String, Address?, Transport)
      # Those that come with Azu, for the error that says what to require.
      OPTIONAL = %w[postmark resend sendgrid ses]

      # Makes `MAIL_URL=scheme:value` build a transport: the block gets what follows the colon, and the default sender.
      # An `ArgumentError` it raises becomes the boot error; do not quote the value in it, which can hold a key.
      def self.register(scheme : String, &block : String, Address? -> Transport) : Nil
        SCHEMES[scheme] = block
      end

      # Keeps what is sent, for specs: `Azu::Mail.deliveries`. The default in the test environment.
      class Memory < Transport
        @messages = [] of Message
        @lock = Mutex.new

        def deliver(message : Message) : Nil
          @lock.synchronize { @messages << message }
        end

        def messages : Array(Message)
          @lock.synchronize { @messages.dup }
        end

        def clear : Nil
          @lock.synchronize { @messages.clear }
        end

        def real? : Bool
          false
        end
      end

      # Writes each message to a directory as an `.eml` file a mail program opens, instead of sending it:
      # `MAIL_URL=file:tmp/mails`. Only the owner can read the files. `bcc` is not in them, as in a sent message.
      class File < Transport
        getter directory : String

        def initialize(@directory : String)
          raise ArgumentError.new("file: needs a directory, for example file:tmp/mails") if @directory.blank?
        end

        # The name is not taken from the message: a subject could be a path. Written under another name first, so
        # whoever watches the directory never opens half a message.
        def deliver(message : Message) : Nil
          Dir.mkdir_p(@directory, 0o700)
          name = "#{Clock.now.to_utc.to_s("%Y%m%dT%H%M%S%L")}-#{Random::Secure.hex(4)}.eml"
          path = ::File.join(@directory, name)
          ::File.write("#{path}.part", message.to_rfc822, perm: 0o600)
          ::File.rename("#{path}.part", path)
        rescue ex : ::File::Error
          raise DeliveryError.new("The mail directory could not be written (#{ex.class.name.split("::").last})", retry: false)
        end

        def real? : Bool
          false
        end
      end

      # Writes who a message was for and its text to the log instead of sending it. The default in
      # development, so a new app "sends" mail without an SMTP server.
      class Log < Transport
        def initialize(@log : ::Log = ::Log.for("azu.mail"))
        end

        def deliver(message : Message) : Nil
          @log.info { "Mail not sent (log transport): #{message.subject.inspect} to #{message.recipients.map(&.email).join(", ")}" }
          @log.debug { message.text || message.html.to_s }
        end

        def real? : Bool
          false
        end
      end
    end
  end
end
