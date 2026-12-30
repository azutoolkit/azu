require "./content"

module Azu
  module Mailbox
    # :nodoc:
    # The headers of a message or a part, unfolded and in their order.
    class Headers
      include Enumerable({String, String})

      # Where the body starts.
      getter body = 0
      getter? cut = false
      getter? broken = false

      @lines = [] of {String, String}

      # The one being read, whose value may go on.
      @name : String?
      @value = IO::Memory.new

      def initialize(bytes : Bytes, limits : Limits)
        index = Lines.skip_empty(bytes)
        read = 0
        while index < bytes.size
          following = Lines.after(bytes, index)
          line = Lines.chomp(bytes[index...following])
          break index = following if line.empty?
          read += 1
          if read > limits.header_lines || following > limits.header_bytes
            @cut = true
          elsif !take(line, first: read == 1)
            break # there are no headers: this is the body
          end
          index = following
        end
        add
        @body = index
      end

      def each(& : {String, String} ->) : Nil
        @lines.each { |line| yield line }
      end

      # The value as it was sent, but for its folding.
      def []?(name : String) : String?
        @lines.each { |(key, value)| return value if key.compare(name, case_insensitive: true).zero? }
        nil
      end

      def all(name : String) : Array(String)
        @lines.compact_map { |(key, value)| value if key.compare(name, case_insensitive: true).zero? }
      end

      # False when *line* shows that there are no headers.
      private def take(line : Bytes, first : Bool) : Bool
        if @name && Content.blank?(line[0])
          @value.write(line)
        elsif start = name_of(line)
          add
          @name, colon = start
          @value.write(line[colon + 1, line.size - colon - 1])
        elsif first
          return Lines.starts?(line, "From ".to_slice) # how a message in an mbox file starts
        else
          @broken = true
        end
        true
      end

      private def add : Nil
        @name.try { |name| @lines << {name, Content.text(@value.to_slice)[0].strip} }
        @value.clear
      end

      private def name_of(line : Bytes) : {String, Int32}?
        colon = line.index(':'.ord.to_u8) || return
        name = line[0, colon]
        return if name.empty? || !name.all? { |byte| 32 <= byte < 127 }
        text = String.new(name).rstrip
        {text, colon} unless text.empty? || text.includes?(' ')
      end
    end

    # :nodoc:
    module Lines
      # Where the line after the one at *index* starts.
      def self.after(bytes : Bytes, index : Int32) : Int32
        bytes.index('\n'.ord.to_u8, index).try(&.+(1)) || bytes.size
      end

      def self.chomp(line : Bytes) : Bytes
        size = line.size
        size -= 1 if size > 0 && line[size - 1] == '\n'.ord
        size -= 1 if size > 0 && line[size - 1] == '\r'.ord
        line[0, size]
      end

      def self.starts?(line : Bytes, prefix : Bytes) : Bool
        line.size >= prefix.size && line[0, prefix.size] == prefix
      end

      def self.skip_empty(bytes : Bytes) : Int32
        bytes.index { |byte| !Content.line_end?(byte) } || bytes.size
      end
    end

    # :nodoc:
    # RFC 2047: text outside ASCII in a header, as `=?UTF-8?B?...?=`.
    module Words
      WORD = /=\?([^?\s*]{1,40})(?:\*[^?\s]{0,40})?\?([BbQq])\?([^?]*+)\?=/

      def self.decode(value : String) : String
        return value unless value.includes?("=?")
        String.build do |io|
          position = 0
          charset, bytes = nil, IO::Memory.new
          value.scan(WORD) do |match|
            between = value.byte_slice(position, match.byte_begin - position)
            # Blanks between two words only separate them, and a character may be split between two
            between = "" if charset && between.blank?
            named = match[1].downcase
            if !between.empty? || charset != named
              io << Content.text(bytes.to_slice, charset)[0] if charset
              bytes.clear
            end
            io << between
            charset = named
            bytes.write(bytes_of(match[2], match[3]))
            position = match.byte_end
          end
          io << Content.text(bytes.to_slice, charset)[0] if charset
          io << value.byte_slice(position)
        end
      end

      private def self.bytes_of(encoding : String, text : String) : Bytes
        return Content.base64(text.to_slice)[0] if encoding.in?("B", "b")
        Content.quoted_printable(text.tr("_", " ").to_slice)[0]
      end
    end

    # :nodoc:
    # A value with parameters: `text/plain; charset=utf-8`.
    struct Parameters
      # More are not read.
      MAX = 100

      getter value : String
      @given = {} of String => String
      # RFC 2231: `filename*0*=UTF-8''...; filename*1*=...`, by name and number.
      @pieces = {} of String => Hash(Int32, {String, Bool})

      def initialize(header : String)
        fields = Split.fields(header, ";", MAX)
        @value = (fields.shift? || "").strip.downcase
        fields.each { |field| read(field) }
      end

      def []?(name : String) : String?
        joined(name) || @given[name]?.try { |value| Words.decode(value) }
      end

      private def read(field : String) : Nil
        key, equals, value = field.partition('=')
        return if equals.empty?
        key, value = key.strip.downcase, Split.unquote(value.strip)
        name, star, number = key.partition('*')
        if star.empty?
          @given[name] ||= value
        else
          encoded = number.empty? || number.ends_with?('*')
          number = number.rchop('*')
          index = number.empty? ? 0 : number.to_i?
          (@pieces[name] ||= {} of Int32 => {String, Bool})[index] ||= {value, encoded} if index && 0 <= index < MAX
        end
      end

      private def joined(name : String) : String?
        pieces = @pieces[name]? || return
        charset = nil
        bytes = IO::Memory.new
        (0...MAX).each do |index|
          value, encoded = pieces[index]? || break
          if encoded && index.zero? && value.count('\'') >= 2
            charset, _, value = value.split('\'', 3)
          end
          encoded ? percent(value.to_slice, bytes) : bytes.write(value.to_slice)
        end
        Content.text(bytes.to_slice, charset.presence)[0] unless bytes.empty?
      end

      private def percent(value : Bytes, io : IO) : Nil
        index = 0
        while index < value.size
          byte = value[index]
          decoded = byte == '%'.ord ? Content.hex(value, index + 1) : nil
          io.write_byte(decoded || byte)
          index += decoded ? 3 : 1
        end
      end
    end

    # :nodoc:
    # Cuts a header at characters that are not inside quotes, comments or angle brackets.
    module Split
      # Comments are left out.
      def self.fields(value : String, separators : String, max : Int32 = Int32::MAX) : Array(String)
        fields = [] of String
        field = String::Builder.new
        place = Place.new
        value.each_char do |char|
          case place.of(char)
          when .comment? then next
          when .free?
            if separators.includes?(char)
              fields << field.to_s
              return fields if fields.size >= max
              field = String::Builder.new
              next
            end
          end
          field << char
        end
        fields << field.to_s
      end

      # Where a character stands, given all those before it.
      private struct Place
        enum Kind
          Free
          Quoted
          Comment
        end

        @quoted = false
        @escaped = false
        @comments = 0

        def of(char : Char) : Kind
          return comment(char) if @comments > 0
          return quoted(char) if @quoted
          case char
          when '"' then @quoted = true
          when '('
            @comments = 1
            return Kind::Comment
          end
          Kind::Free
        end

        private def quoted(char : Char) : Kind
          @quoted = false if char == '"' && !@escaped
          @escaped = char == '\\' && !@escaped
          Kind::Quoted
        end

        private def comment(char : Char) : Kind
          unless @escaped
            @comments += 1 if char == '('
            @comments -= 1 if char == ')'
          end
          @escaped = char == '\\' && !@escaped
          Kind::Comment
        end
      end

      def self.unquote(value : String) : String
        return value unless value.size >= 2 && value.starts_with?('"') && value.ends_with?('"')
        value[1..-2].gsub(/\\(["\\])/, "\\1") # not the backslashes of C:\\a.txt
      end
    end

    # :nodoc:
    module Addresses
      # The addresses of a header such as `To`, and whether all could be read. `Team: a@example.com, b@example.com;` is
      # a group: its name is dropped.
      def self.parse(header : String) : {Array(Address), Bool}
        clean = true
        found = Split.fields(header, ",;").compact_map do |field|
          next if field.blank?
          address = address(field)
          # "undisclosed-recipients:" has none
          clean = false unless address || field.strip.ends_with?(':')
          address
        end
        {found, clean}
      end

      private def self.address(field : String) : Address?
        name = nil
        if (start = field.rindex('<')) && (finish = field.index('>', start))
          name = name(field[0, start])
          field = field[(start + 1)...finish]
        elsif colon = field.index(':')
          field = field[(colon + 1)..]
        end
        email = field.strip
        # Asked before, since raising for each of thousands takes long
        Address.new(email, name) if email.bytesize <= 254 && email.matches?(Address::ADDRESS)
      end

      private def self.name(text : String) : String?
        text = text.strip
        text = text.partition(':')[2].strip if text.includes?(':') && !text.starts_with?('"')
        Content.line(Words.decode(Split.unquote(text))).presence
      end
    end
  end
end
