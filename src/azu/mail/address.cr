require "base64"
require "json"

module Azu
  module Mail
    # A mailbox: an address and an optional display name.
    #
    # `Address.parse` reads `"ada@example.com"` and `"Ada Lovelace <ada@example.com>"`. Anything that could
    # change the message it is written into (a line break, a second address, angle brackets in the address)
    # is refused with `InvalidAddress`, so a value from a form cannot add recipients or headers.
    struct Address
      include JSON::Serializable

      ADDRESS = /\A[^\s<>@,;:"()\[\]\\[:cntrl:]]+@[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?\z/

      getter email : String
      getter name : String?

      def initialize(email : String, name : String? = nil)
        @email = email.strip
        @name = name.try(&.strip).presence
        raise InvalidAddress.new("#{@email.inspect} is not an email address") unless @email.matches?(ADDRESS) && @email.bytesize <= 254
        raise InvalidAddress.new("A display name cannot contain a line break") if @name.try(&.matches?(/[\r\n]/))
      end

      def self.parse(value : String) : Address
        if match = value.match(/\A\s*(.*?)\s*<([^<>]*)>\s*\z/m)
          new(match[2], match[1].strip('"'))
        else
          new(value)
        end
      end

      def self.parse(value : Address) : Address
        value
      end

      # As it is written in a header: `ada@example.com` or `"Ada Lovelace" <ada@example.com>`.
      def to_s(io : IO) : Nil
        if name = @name
          io << Header.phrase(name) << " <" << @email << '>'
        else
          io << @email
        end
      end
    end

    # Header text. Non-ASCII text becomes RFC 2047 encoded words, cut between characters.
    module Header
      NAME = /\A[A-Za-z0-9-]+\z/

      def self.encode(value : String) : String
        return value if value.ascii_only?

        words = [] of String
        chunk = String::Builder.new
        size = 0
        value.each_char do |char|
          if size + char.bytesize > 45
            words << chunk.to_s
            chunk = String::Builder.new
            size = 0
          end
          chunk << char
          size += char.bytesize
        end
        words << chunk.to_s
        words.map { |word| "=?UTF-8?B?#{Base64.strict_encode(word)}?=" }.join("\r\n ")
      end

      # A display name: a quoted string when ASCII, encoded words otherwise.
      def self.phrase(name : String) : String
        name.ascii_only? ? %("#{name.gsub(/(["\\])/, "\\\\\\1")}") : encode(name)
      end

      def self.check!(name : String, value : String) : Nil
        raise InvalidMessage.new("#{name.inspect} is not a header name") unless name.matches?(NAME)
        raise InvalidMessage.new("The #{name} header contains a line break") if value.matches?(/[\r\n]/)
      end
    end
  end
end
