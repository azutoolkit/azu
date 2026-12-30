require "./header"

module Azu
  module Mailbox
    alias Address = ::Azu::Mail::Address

    # What could not be read of a message. The words say nothing of its content, so they can be logged.
    enum Problem
      # A line among the headers that is none.
      BrokenHeader
      # Headers over the limits were left out.
      TooManyHeaders
      TooManyParts
      # Parts nested too deep were not opened.
      TooDeep
      # A part of several without the text that separates them, or without the last one.
      BrokenParts
      # Base64 or quoted-printable with something else in it, or another encoding.
      BrokenEncoding
      UnknownCharset
      BrokenAddress
      BrokenDate
    end

    # A file that came with a message, or a part that is not its body.
    struct Attachment
      # Without a path or control characters. Nil when the sender gave none.
      getter filename : String?
      # What the sender says it is.
      getter content_type : String
      getter content : Bytes
      # The HTML body shows it with `<img src="cid:...">`.
      getter content_id : String?

      def initialize(@filename, @content_type, @content, @content_id = nil)
      end
    end

    # A message someone sent. Everything in it is the sender's word: `from` proves nothing about who that is, and `html`
    # is a stranger's markup.
    class Mail
      getter from : Address?
      getter reply_to : Address?
      getter to : Array(Address)
      getter cc : Array(Address)
      getter bcc : Array(Address)
      # On one line. Empty when there is none.
      getter subject : String
      # When the sender says it was sent.
      getter date : Time?
      # Without the angle brackets.
      getter message_id : String?
      getter in_reply_to : String?
      getter references : Array(String)
      # Line ends are `\n`.
      getter text : String?
      getter html : String?
      getter attachments : Array(Attachment)
      # What could not be read, each once.
      getter problems : Array(Problem)

      @headers : Headers

      # :nodoc:
      def initialize(@headers : Headers, @text : String?, @html : String?, @attachments : Array(Attachment), @problems : Array(Problem))
        @to, @cc, @bcc = addresses("To"), addresses("Cc"), addresses("Bcc")
        @from, @reply_to = addresses("From").first?, addresses("Reply-To").first?
        @subject = header("Subject") || ""
        @date = read_date
        @message_id = ids("Message-ID").first?
        @in_reply_to = ids("In-Reply-To").first?
        @references = ids("References")
      end

      # The first header of that name, decoded and on one line.
      def header(name : String) : String?
        @headers[name]?.try { |value| Content.line(Words.decode(value)) }
      end

      # All headers of that name, in their order: the first `Received` is the last server.
      def headers(name : String) : Array(String)
        @headers.all(name).map { |value| Content.line(Words.decode(value)) }
      end

      # `to`, `cc` and `bcc`, each address once.
      def recipients : Array(Address)
        (to + cc + bcc).uniq(&.email.downcase)
      end

      # Whether a program sent it: an automatic reply, a mailing list, a mail that could not be delivered. Answering one can
      # start a loop.
      def automatic? : Bool
        submitted = header("Auto-Submitted")
        return true if submitted && submitted.partition(';')[0].strip.downcase != "no"
        return true if header("Precedence").try(&.downcase).in?("bulk", "junk", "list", "auto_reply")
        return true if header("Return-Path").try(&.delete(" ")) == "<>"
        return true if %w[List-Id X-Auto-Response-Suppress X-Autoreply].any? { |name| @headers[name]? }
        header("Content-Type").try(&.downcase.starts_with?("multipart/report")) || false
      end

      private def addresses(name : String) : Array(Address)
        found, clean = Addresses.parse(@headers.all(name).join(','))
        problem(Problem::BrokenAddress) unless clean
        found
      end

      private def ids(name : String) : Array(String)
        value = @headers[name]? || return [] of String
        found = value.scan(/<([^<>\s]{1,995})>/).map(&.[1])
        found.empty? && !value.empty? && value.bytesize <= 995 && !value.matches?(/[\s<>]/) ? [value] : found
      end

      private def read_date : Time?
        value = @headers["Date"]? || return
        Time.parse_rfc2822(value.byte_slice(0, 100).scrub.partition('(')[0].strip)
      rescue Time::Format::Error | Time::Location::InvalidTimezoneOffsetError | ArgumentError | OverflowError
        problem(Problem::BrokenDate)
        nil
      end

      private def problem(problem : Problem) : Nil
        @problems << problem unless @problems.includes?(problem)
      end
    end
  end
end
