require "base64"
require "json"
require "random/secure"

module Azu
  module Mail
    # A file sent with a message.
    struct Attachment
      include JSON::Serializable

      getter filename : String
      getter content_type : String
      @[JSON::Field(converter: Azu::Mail::Attachment::Base64Bytes)]
      getter content : Bytes

      def initialize(@filename : String, @content : Bytes, @content_type : String = "application/octet-stream")
        raise InvalidMessage.new("An attachment name cannot contain a line break, a quote or a path") if @filename.matches?(/[\r\n"\/\\]/) || @filename.empty?
        raise InvalidMessage.new("#{@content_type.inspect} is not a content type") unless @content_type.matches?(/\A[\w.+-]+\/[\w.+-]+\z/)
      end

      def self.new(filename : String, content : String, content_type : String = "application/octet-stream") : Attachment
        new(filename, content.to_slice, content_type)
      end

      module Base64Bytes
        def self.to_json(value : Bytes, json : JSON::Builder) : Nil
          json.string(Base64.strict_encode(value))
        end

        def self.from_json(pull : JSON::PullParser) : Bytes
          Base64.decode(pull.read_string)
        end
      end
    end

    # One email. Built by a mailer (`Azu::Mailer#mail`) or directly; `deliver` hands it to the configured
    # transport. It serializes to JSON, which is how `deliver_later` stores it in a job.
    class Message
      include JSON::Serializable

      # Headers the message writes itself; `headers` cannot replace them.
      RESERVED = %w[from to cc bcc reply-to subject date message-id mime-version content-type content-transfer-encoding]

      property from : Address?
      property to : Array(Address)
      property cc : Array(Address)
      property bcc : Array(Address)
      property reply_to : Address?
      property subject : String
      property text : String?
      property html : String?
      getter headers : Hash(String, String)
      getter attachments : Array(Attachment)
      # The mailer and action that built it (`UserMailer#welcome`), for logs and the dev dashboard.
      property origin : String?

      def initialize(*, to, @subject : String, from = nil, cc = nil, bcc = nil, reply_to = nil,
                     @text : String? = nil, @html : String? = nil, @headers = {} of String => String,
                     @attachments = [] of Attachment, @origin : String? = nil)
        @from = from.try { |value| Address.parse(value) }
        @reply_to = reply_to.try { |value| Address.parse(value) }
        @to = Message.addresses(to)
        @cc = Message.addresses(cc)
        @bcc = Message.addresses(bcc)
      end

      protected def self.addresses(value : Nil) : Array(Address)
        [] of Address
      end

      protected def self.addresses(value : String | Address) : Array(Address)
        [Address.parse(value)]
      end

      protected def self.addresses(value : Enumerable) : Array(Address)
        value.map { |entry| Address.parse(entry) }.to_a
      end

      def attach(filename : String, content : Bytes | String, content_type : String = "application/octet-stream") : self
        @attachments << Attachment.new(filename, content, content_type)
        self
      end

      def header(name : String, value : String) : self
        Header.check!(name, value)
        raise InvalidMessage.new("The #{name} header is written by the message itself") if RESERVED.includes?(name.downcase)
        @headers[name] = value
        self
      end

      # Everyone the message goes to, `bcc` included, once each.
      def recipients : Array(Address)
        (to + cc + bcc).uniq(&.email.downcase)
      end

      # Raises `InvalidMessage` unless the message can be sent: a sender, a recipient, a one-line subject
      # and a body.
      def validate! : Nil
        raise InvalidMessage.new("The message has no sender: pass `from:` or set `config.mail.from` (MAIL_FROM)") unless from
        raise InvalidMessage.new("The message has no recipient") if recipients.empty?
        raise InvalidMessage.new("The subject contains a line break") if subject.matches?(/[\r\n]/)
        raise InvalidMessage.new("The message has no body: give it text, HTML or both") unless text || html
        headers.each { |name, value| Header.check!(name, value) }
      end

      # Sends the message now through `transport`. Raises what the transport raises.
      def deliver(transport : Transport = Mail.config.transport) : Nil
        Mail.deliver(self, transport)
      end

      # The message as it travels (RFC 5322, CRLF line ends, bodies in base64). `bcc` is not written.
      def to_rfc822(date : Time = Clock.now, message_id : String = Message.generate_id(from)) : String
        validate!
        String.build do |io|
          line(io, "From", from.to_s)
          line(io, "To", to.join(", ")) unless to.empty?
          line(io, "Cc", cc.join(", ")) unless cc.empty?
          reply_to.try { |address| line(io, "Reply-To", address.to_s) }
          line(io, "Subject", Header.encode(subject))
          line(io, "Date", date.to_rfc2822)
          line(io, "Message-ID", message_id)
          headers.each { |name, value| line(io, name, Header.encode(value)) unless RESERVED.includes?(name.downcase) }
          line(io, "MIME-Version", "1.0")
          attachments.empty? ? content(io) : mixed(io)
        end
      end

      protected def self.generate_id(from : Address?) : String
        domain = from.try(&.email.rpartition('@').last) || "localhost"
        "<#{Random::Secure.hex(16)}@#{domain}>"
      end

      private def line(io : IO, name : String, value : String) : Nil
        io << name << ": " << value << "\r\n"
      end

      # Base64 never writes `=_`, so no encoded line can be taken for a boundary.
      private def boundary : String
        "=_azu_#{Random::Secure.hex(16)}"
      end

      private def mixed(io : IO) : Nil
        outer = boundary
        io << "Content-Type: multipart/mixed; boundary=\"" << outer << "\"\r\n\r\n"
        io << "--" << outer << "\r\n"
        content(io)
        attachments.each do |attachment|
          io << "\r\n--" << outer << "\r\n"
          io << "Content-Type: " << attachment.content_type << "; name=\"" << Header.encode(attachment.filename) << "\"\r\n"
          io << "Content-Disposition: attachment; filename=\"" << Header.encode(attachment.filename) << "\"\r\n"
          encoded(io, attachment.content)
        end
        io << "\r\n--" << outer << "--\r\n"
      end

      # The text part first and the HTML part last, the one clients prefer.
      private def content(io : IO) : Nil
        plain, rich = text, html
        if plain && rich
          inner = boundary
          io << "Content-Type: multipart/alternative; boundary=\"" << inner << "\"\r\n\r\n"
          io << "--" << inner << "\r\n"
          part(io, "text/plain", plain)
          io << "\r\n--" << inner << "\r\n"
          part(io, "text/html", rich)
          io << "\r\n--" << inner << "--\r\n"
        elsif rich
          part(io, "text/html", rich)
        else
          part(io, "text/plain", plain.to_s)
        end
      end

      private def part(io : IO, type : String, body : String) : Nil
        io << "Content-Type: " << type << "; charset=UTF-8\r\n"
        encoded(io, body.gsub(/\r\n|\r|\n/, "\r\n").to_slice)
      end

      private def encoded(io : IO, bytes : Bytes) : Nil
        io << "Content-Transfer-Encoding: base64\r\n\r\n"
        io << Base64.encode(bytes).gsub("\n", "\r\n").rstrip
      end
    end
  end
end
