require "base64"
require "json"
require "random/secure"

module Azu
  module Mail
    # A file sent with a message. With a `content_id` it is part of the HTML body, which shows it with
    # `<img src="cid:logo.png">`, instead of a file next to it.
    struct Attachment
      include JSON::Serializable

      CONTENT_ID = /\A[A-Za-z0-9._+-]+(?:@[A-Za-z0-9.-]+)?\z/

      getter filename : String
      getter content_type : String
      @[JSON::Field(converter: Azu::Mail::Attachment::Base64Bytes)]
      getter content : Bytes
      getter content_id : String?

      def initialize(@filename : String, @content : Bytes, @content_type : String = "application/octet-stream", @content_id : String? = nil)
        raise InvalidMessage.new("An attachment name cannot contain a line break, a quote or a path") if @filename.matches?(/[\r\n"\/\\]/) || @filename.empty?
        raise InvalidMessage.new("#{@content_type.inspect} is not a content type") unless @content_type.matches?(/\A[\w.+-]+\/[\w.+-]+\z/)
        if id = @content_id
          raise InvalidMessage.new("#{id.inspect} is not a content id: letters, digits, dots, dashes, underscores and plus signs") unless id.matches?(CONTENT_ID)
        end
      end

      def self.new(filename : String, content : String, content_type : String = "application/octet-stream", content_id : String? = nil) : Attachment
        new(filename, content.to_slice, content_type, content_id)
      end

      # Shown inside the HTML body.
      def inline? : Bool
        !content_id.nil?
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

      # Adds a file the HTML body shows: `<img src="cid:logo.png">` for `inline("logo.png", bytes, "image/png")`.
      # Give *cid* when the file name has characters an id cannot have, or to name it differently in the template.
      def inline(filename : String, content : Bytes | String, content_type : String, cid : String = filename) : self
        @attachments << Attachment.new(filename, content, content_type, cid)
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

      # Raises `InvalidMessage` unless the message can be sent: a sender, a recipient, a one-line subject,
      # a body, and an HTML one when there are inline files.
      def validate! : Nil
        raise InvalidMessage.new("The message has no sender: pass `from:` or set `config.mail.from` (MAIL_FROM)") unless from
        raise InvalidMessage.new("The message has no recipient") if recipients.empty?
        raise InvalidMessage.new("The subject contains a line break") if subject.matches?(/[\r\n]/)
        raise InvalidMessage.new("The message has no body: give it text, HTML or both") unless text || html
        headers.each { |name, value| Header.check!(name, value) }
        validate_inline!
      end

      private def validate_inline! : Nil
        ids = attachments.compact_map(&.content_id)
        return if ids.empty?
        raise InvalidMessage.new("The message has inline files and no HTML body to show them") unless html
        raise InvalidMessage.new("Two inline files have the same content id") unless ids.uniq.size == ids.size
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
          files = attachments.reject(&.inline?)
          files.empty? ? content(io) : mixed(io, files)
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

      private def mixed(io : IO, files : Array(Attachment)) : Nil
        outer = boundary
        io << "Content-Type: multipart/mixed; boundary=\"" << outer << "\"\r\n\r\n"
        io << "--" << outer << "\r\n"
        content(io)
        files.each { |file| file_part(io, outer, file) }
        io << "\r\n--" << outer << "--\r\n"
      end

      private def file_part(io : IO, boundary : String, file : Attachment) : Nil
        name = Header.encode(file.filename)
        io << "\r\n--" << boundary << "\r\n"
        io << "Content-Type: " << file.content_type << "; name=\"" << name << "\"\r\n"
        file.content_id.try { |id| io << "Content-ID: <" << id << ">\r\n" }
        io << "Content-Disposition: " << (file.inline? ? "inline" : "attachment") << "; filename=\"" << name << "\"\r\n"
        encoded(io, file.content)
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
          rich_part(io, rich)
          io << "\r\n--" << inner << "--\r\n"
        elsif rich
          rich_part(io, rich)
        else
          part(io, "text/plain", plain.to_s)
        end
      end

      # The HTML body, with the files it shows in one `multipart/related` part.
      private def rich_part(io : IO, body : String) : Nil
        files = attachments.select(&.inline?)
        return part(io, "text/html", body) if files.empty?

        related = boundary
        io << "Content-Type: multipart/related; type=\"text/html\"; boundary=\"" << related << "\"\r\n\r\n"
        io << "--" << related << "\r\n"
        part(io, "text/html", body)
        files.each { |file| file_part(io, related, file) }
        io << "\r\n--" << related << "--\r\n"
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
