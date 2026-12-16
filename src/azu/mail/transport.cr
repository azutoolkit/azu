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
