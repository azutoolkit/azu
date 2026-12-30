require "./mail"

module Azu
  module Mailbox
    # :nodoc:
    # Finds the bodies and the files of one message.
    class Parser
      @text : String?
      @html : String?
      @attachments = [] of Attachment
      @problems = [] of Problem
      @parts = 0

      def initialize(@limits : Limits)
      end

      def parse(bytes : Bytes) : Mail
        headers = part(bytes, 0, "text/plain")
        Mail.new(headers, @text, @html, @attachments, @problems)
      end

      private def part(bytes : Bytes, depth : Int32, default : String) : Headers
        headers = Headers.new(bytes, @limits)
        problem(Problem::BrokenHeader) if headers.broken?
        problem(Problem::TooManyHeaders) if headers.cut?
        body = bytes + headers.body
        type = Parameters.new(headers["Content-Type"]? || default)

        if type.value.starts_with?("multipart/") && (boundary = type["boundary"]?.presence)
          return headers if depth < @limits.depth && several(body, boundary, depth, type.value)
          problem(depth < @limits.depth ? Problem::BrokenParts : Problem::TooDeep)
        elsif type.value.starts_with?("multipart/")
          problem(Problem::BrokenParts)
        end
        leaf(headers, type, body)
        headers
      end

      # False when there is no part.
      private def several(body : Bytes, boundary : String, depth : Int32, type : String) : Bool
        default = type == "multipart/digest" ? "message/rfc822" : "text/plain"
        any = false
        ended = Boundary.new(boundary).each(body) do |bytes|
          any = true
          if @parts >= @limits.parts
            problem(Problem::TooManyParts)
            return true
          end
          @parts += 1
          part(bytes, depth + 1, default)
        end
        problem(Problem::BrokenParts) unless ended
        any
      end

      private def leaf(headers : Headers, type : Parameters, body : Bytes) : Nil
        encoding = Split.fields(headers["Content-Transfer-Encoding"]? || "", ";").first.strip.downcase
        content, clean = Content.decode(body, encoding)
        problem(Problem::BrokenEncoding) unless clean
        disposition = Parameters.new(headers["Content-Disposition"]? || "")
        filename = filename(disposition["filename"]? || type["name"]?)
        return if filename.nil? && disposition.value != "attachment" && body?(content, type)
        @attachments << Attachment.new(filename, content_type(type.value), content, content_id(headers))
      end

      # Whether this is the text or the HTML of the message: the first of each.
      private def body?(content : Bytes, type : Parameters) : Bool
        if @html.nil? && type.value == "text/html"
          @html = text(content, type)
        elsif @text.nil? && (type.value == "text/plain" || partless?(type))
          @text = text(content, type)
        else
          return false
        end
        true
      end

      # A message that says it has parts and has none is shown as it is.
      private def partless?(type : Parameters) : Bool
        type.value.starts_with?("multipart/") && @parts.zero?
      end

      private def text(content : Bytes, type : Parameters) : String
        text, known = Content.text(content, type["charset"]?)
        problem(Problem::UnknownCharset) unless known
        text.gsub("\r\n", "\n")
      end

      private def content_type(value : String) : String
        value.matches?(/\A[\w.+-]{1,127}\/[\w.+-]{1,127}\z/) ? value : "application/octet-stream"
      end

      private def content_id(headers : Headers) : String?
        headers["Content-ID"]?.try { |value| Content.line(value).lchop('<').rchop('>').presence }
      end

      # The last part of a path, whose separator may be that of another system; at most 255 bytes, with its extension.
      private def filename(given : String?) : String?
        name = Content.line(given || return).split(/[\/\\]/).last.strip
        return if name.empty? || name.in?(".", "..")
        return name if name.bytesize <= 255
        extension = File.extname(name)
        extension = "" if extension.bytesize > 20
        "#{name.byte_slice(0, 255 - extension.bytesize).scrub("")}#{extension}"
      end

      private def problem(problem : Problem) : Nil
        @problems << problem unless @problems.includes?(problem)
      end
    end

    # :nodoc:
    # The line that separates the parts of a `multipart/*` body.
    struct Boundary
      @line : Bytes

      def initialize(boundary : String)
        @line = "--#{boundary}".to_slice
      end

      # Yields each part without the line end before the boundary. False when the last boundary is missing: the last part
      # then goes on to the end.
      def each(body : Bytes, & : Bytes ->) : Bool
        start = nil
        index = 0
        while index < body.size
          following = Lines.after(body, index)
          if kind = kind(body[index...following])
            yield Lines.chomp(body[start...index]) if start
            return true if kind.last?
            start = following
          end
          index = following
        end
        yield body + start if start
        false
      end

      private enum Kind
        Next
        Last
      end

      private def kind(line : Bytes) : Kind?
        return unless Lines.starts?(line, @line)
        rest = line + @line.size
        last = Lines.starts?(rest, "--".to_slice)
        rest += 2 if last
        # A longer boundary may start with this one
        return unless rest.all? { |byte| Content.blank?(byte) || Content.line_end?(byte) }
        last ? Kind::Last : Kind::Next
      end
    end
  end
end
