require "base64"
require "openssl"
require "socket"
require "uri"

module Azu
  module Mail
    abstract class Transport
      # Sends over SMTP, checking the server's answer at every step.
      #
      # ```
      # Azu::Mail::Transport::Smtp.from_url("smtp://user:password@smtp.example.com:587") # STARTTLS
      # Azu::Mail::Transport::Smtp.from_url("smtps://user:password@smtp.example.com")    # TLS from the first byte (465)
      # Azu::Mail::Transport::Smtp.from_url("smtp://localhost:1025?tls=none")            # a local catcher
      # ```
      #
      # The certificate is always verified. Credentials are sent only over TLS; `tls=none` with a user name is
      # accepted for a loopback host alone.
      class Smtp < Transport
        enum Security
          StartTls
          Tls
          None
        end

        LOOPBACK = {"localhost", "127.0.0.1", "::1"}

        getter host : String
        getter port : Int32
        getter security : Security
        property connect_timeout : Time::Span = 10.seconds
        property io_timeout : Time::Span = 15.seconds
        # The whole conversation.
        property deadline : Time::Span = 30.seconds
        # For specs: the TLS context used instead of the default one.
        property tls_context : OpenSSL::SSL::Context::Client? = nil

        def initialize(@host : String, @port : Int32 = 587, @username : String? = nil, @password : String? = nil,
                       @security : Security = Security::StartTls, @helo : String = "localhost")
          if @security.none? && @username && !LOOPBACK.includes?(@host)
            raise ArgumentError.new("SMTP credentials are not sent without TLS: drop tls=none for #{@host}, or drop the user name")
          end
        end

        def self.from_url(url : String, helo : String = "localhost") : Smtp
          uri = URI.parse(url)
          host = uri.hostname.presence || raise ArgumentError.new("The SMTP URL names no host")
          implicit = uri.scheme == "smtps"
          raise ArgumentError.new("An SMTP URL starts with smtp:// or smtps://") unless implicit || uri.scheme == "smtp"

          security =
            case tls = uri.query_params["tls"]?
            when nil, "starttls" then implicit ? Security::Tls : Security::StartTls
            when "tls"           then Security::Tls
            when "none"          then Security::None
            else                      raise ArgumentError.new("tls=#{tls} is not starttls, tls or none")
            end
          new(host, uri.port || (security.tls? ? 465 : 587), uri.user.presence, uri.password, security, helo)
        end

        def deliver(message : Message) : Nil
          sender = message.from || raise InvalidMessage.new("The message has no sender")
          data = message.to_rfc822
          socket = begin
            TCPSocket.new(@host, @port, connect_timeout: connect_timeout)
          rescue ex : Socket::Error | IO::Error
            raise DeliveryError.new("SMTP server could not be reached (#{ex.class.name.split("::").last})", retry: true)
          end
          socket.read_timeout = io_timeout
          socket.write_timeout = io_timeout

          accepted = Atomic(Int32).new(0)
          outcome = ::Channel(Exception?).new(1)
          spawn(name: "azu-mail-smtp") { outcome.send(run(socket, sender, message.recipients, data, accepted)) }
          select
          when failure = outcome.receive
            raise failure if failure
          when timeout(deadline)
            socket.close rescue nil
            # Time ran out after the server took the message (only its goodbye was slow): the mail is sent.
            raise DeliveryError.new("SMTP server did not finish in time", retry: true) if accepted.get.zero?
          end
        end

        # Once the server has accepted the message nothing that happens afterwards (a failing QUIT, a dropped
        # connection) makes the send a failure: a retry would send it twice.
        private def run(socket : TCPSocket, sender : Address, recipients : Array(Address), data : String, accepted : Atomic(Int32)) : Exception?
          converse(socket, sender, recipients, data, accepted)
          nil
        rescue ex : DeliveryError
          ex
        rescue ex : IO::Error | OpenSSL::SSL::Error
          accepted.get > 0 ? nil : connection_failure(ex)
        rescue ex
          accepted.get > 0 ? nil : ex
        ensure
          socket.close rescue nil
        end

        private def connection_failure(ex : Exception) : DeliveryError
          text = ex.message.to_s.downcase
          untrusted = ex.is_a?(OpenSSL::SSL::Error) && (text.includes?("verif") || text.includes?("certificate") || text.includes?("hostname"))
          DeliveryError.new(untrusted ? "SMTP server's certificate was not accepted" : "SMTP connection failed (#{ex.class.name.split("::").last})", retry: !untrusted)
        end

        private def converse(socket : TCPSocket, sender : Address, recipients : Array(Address), data : String, accepted : Atomic(Int32)) : Nil
          io : IO = @security.tls? ? secure(socket) : socket
          expect(read_reply(io), 220)
          features = command(io, "EHLO #{@helo}", 250)
          if @security.start_tls?
            command(io, "STARTTLS", 220)
            io = secure(socket)
            features = command(io, "EHLO #{@helo}", 250)
          end
          authenticate(io, features)
          command(io, "MAIL FROM:<#{sender.email}>", 250)
          recipients.each { |recipient| command(io, "RCPT TO:<#{recipient.email}>", 250, 251) }
          command(io, "DATA", 354)
          io.print(Smtp.dot_stuff(data))
          io.print("\r\n.\r\n")
          io.flush
          expect(read_reply(io), 250)
          accepted.set(1)
          begin
            command(io, "QUIT", 221)
          rescue
            # a rude or missing goodbye does not matter
          end
        end

        private def secure(socket : TCPSocket) : IO
          OpenSSL::SSL::Socket::Client.new(socket, context: tls_context || OpenSSL::SSL::Context::Client.new, sync_close: false, hostname: @host)
        end

        private def authenticate(io : IO, features : String) : Nil
          username = @username || return
          password = @password.to_s
          if features.matches?(/^250[ -]AUTH\b.*\bPLAIN\b/im)
            command(io, "AUTH PLAIN #{Base64.strict_encode("\0#{username}\0#{password}")}", 235)
          else
            command(io, "AUTH LOGIN", 334)
            command(io, Base64.strict_encode(username), 334)
            command(io, Base64.strict_encode(password), 235)
          end
        end

        private def command(io : IO, line : String, *accepted : Int32) : String
          io.print("#{line}\r\n")
          io.flush
          expect(read_reply(io), *accepted)
        end

        # The whole reply (continuation lines `250-...` included) as {code, text}.
        private def read_reply(io : IO) : {Int32, String}
          text = String::Builder.new
          loop do
            line = io.gets(4096) || raise DeliveryError.new("SMTP server closed the connection", retry: true)
            text << line.rstrip << '\n'
            code = line[0, 3].to_i? || raise DeliveryError.new("SMTP server sent a reply that is not understood", retry: false)
            return {code, text.to_s} unless line.size > 3 && line[3] == '-'
          end
        end

        # The answer never reaches the error message: it can quote the credentials or the recipient.
        private def expect(reply : {Int32, String}, *accepted : Int32) : String
          code, text = reply
          return text if accepted.includes?(code)

          raise DeliveryError.new("SMTP server answered #{code} where #{accepted.join(" or ")} was expected", retry: (400..499).includes?(code))
        end

        # A line that starts with "." would be read as the end of the message or have its dot eaten.
        def self.dot_stuff(message : String) : String
          message.gsub(/\r\n|\r|\n/, "\r\n").gsub(/^\./m, "..")
        end
      end
    end
  end
end
