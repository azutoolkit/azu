module Azu
  module Mailbox
    # :nodoc:
    # Turns the bytes of a part into what its sender wrote. Each method also says whether that was possible.
    module Content
      # The charsets that are read, and what iconv calls them where that differs. A message names its charset, so no other
      # name gets to iconv. UTF-7 is left out on purpose: it hides markup from whoever looks for it.
      # As browsers do, Latin-1 is read as Windows-1252, which is what its senders mean.
      CHARSETS = begin
        names = %w[iso-8859-2 iso-8859-3 iso-8859-4 iso-8859-5 iso-8859-6 iso-8859-7 iso-8859-8 iso-8859-9 iso-8859-10
          iso-8859-13 iso-8859-14 iso-8859-15 iso-8859-16 windows-1250 windows-1251 windows-1252 windows-1253 windows-1254
          windows-1255 windows-1256 windows-1257 windows-1258 koi8-r koi8-u gb18030 big5 euc-jp euc-kr shift_jis
          iso-2022-jp utf-16 utf-16le utf-16be].to_h { |name| {name, name} }
        names.merge({"iso-8859-1" => "windows-1252", "latin1" => "windows-1252", "iso8859-1" => "windows-1252",
                     "cp1252" => "windows-1252", "cp1251" => "windows-1251", "iso-8859-8-i" => "iso-8859-8",
                     "gb2312" => "gb18030", "gbk" => "gb18030", "ks_c_5601-1987" => "euc-kr", "sjis" => "shift_jis"})
      end

      INVALID_BASE64 = 255_u8
      BASE64         = begin
        table = StaticArray(UInt8, 256).new(INVALID_BASE64)
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".each_byte.with_index { |byte, index| table[byte] = index.to_u8 }
        table
      end

      # *encoding* is the `Content-Transfer-Encoding`.
      def self.decode(body : Bytes, encoding : String) : {Bytes, Bool}
        case encoding
        when "base64"                     then base64(body)
        when "quoted-printable"           then quoted_printable(body)
        when "", "7bit", "8bit", "binary" then {body, true}
        else                                   {body, false}
        end
      end

      # Skips what is not base64, and reads on after a padding, as some senders join pieces.
      def self.base64(body : Bytes) : {Bytes, Bool}
        decoded = IO::Memory.new(body.size // 4 * 3 + 3)
        clean = true
        bits, count = 0_u32, 0
        body.each do |byte|
          value = BASE64[byte]
          if value != INVALID_BASE64
            bits = (bits << 6) | value
            count += 1
            next if count < 4
            decoded.write_byte((bits >> 16).to_u8!)
            decoded.write_byte((bits >> 8).to_u8!)
            decoded.write_byte(bits.to_u8!)
          elsif byte == '='.ord
            clean = false if count == 1
            rest(decoded, bits, count)
          else
            clean = false unless blank?(byte) || line_end?(byte)
            next
          end
          bits, count = 0_u32, 0
        end
        rest(decoded, bits, count)
        {decoded.to_slice, clean && count != 1}
      end

      # The one or two bytes of a group that is not full.
      private def self.rest(decoded : IO, bits : UInt32, count : Int32) : Nil
        decoded.write_byte((bits >> (count == 3 ? 10 : 4)).to_u8!) if count >= 2
        decoded.write_byte((bits >> 2).to_u8!) if count == 3
      end

      def self.quoted_printable(body : Bytes) : {Bytes, Bool}
        decoded = IO::Memory.new(body.size)
        clean = true
        index = 0
        while index < body.size
          byte = body[index]
          index += 1
          if byte != '='.ord
            decoded.write_byte(byte)
          elsif value = hex(body, index)
            decoded.write_byte(value)
            index += 2
          elsif following = soft_break(body, index)
            index = following
          else
            clean = false
            decoded.write_byte(byte)
          end
        end
        {decoded.to_slice, clean}
      end

      # The byte the two hexadecimal digits at *index* stand for.
      def self.hex(bytes : Bytes, index : Int32) : UInt8?
        return if index + 1 >= bytes.size
        high = bytes[index].unsafe_chr.to_i?(16) || return
        low = bytes[index + 1].unsafe_chr.to_i?(16) || return
        (high * 16 + low).to_u8
      end

      # Where the next line starts, when only blanks are left of this one.
      private def self.soft_break(body : Bytes, index : Int32) : Int32?
        while index < body.size && (blank?(body[index]) || body[index] == '\r'.ord)
          index += 1
        end
        return index if index == body.size
        index + 1 if body[index] == '\n'.ord
      end

      # *bytes* as valid UTF-8 without NUL. Without a charset it is UTF-8 if it can be, else Windows-1252.
      def self.text(bytes : Bytes, charset : String? = nil) : {String, Bool}
        name = charset.try(&.downcase)
        known = true
        text = String.new(bytes)
        unless name.in?("utf-8", "utf8")
          if encoding = CHARSETS[name]?
            text = convert(bytes, encoding)
          else
            known = name.nil? || name.in?("us-ascii", "ascii")
            text = convert(bytes, "windows-1252") unless text.valid_encoding?
          end
        end
        text = text.scrub unless text.valid_encoding?
        {text.includes?('\0') ? text.delete('\0') : text, known}
      end

      private def self.convert(bytes : Bytes, encoding : String) : String
        String.new(bytes, encoding, invalid: :skip)
      rescue ArgumentError # this system's iconv does not have it
        String.new(bytes).scrub
      end

      # One line, without control characters and those that turn the direction of the text around.
      def self.line(text : String) : String
        text.gsub { |char| char.control? || '\u202A' <= char <= '\u202E' || '\u2066' <= char <= '\u2069' ? ' ' : char }.strip
      end

      def self.blank?(byte : UInt8) : Bool
        byte == ' '.ord || byte == '\t'.ord
      end

      def self.line_end?(byte : UInt8) : Bool
        byte == '\n'.ord || byte == '\r'.ord
      end
    end
  end
end
