require "html"

module Azu
  module Helpers
    # Cuts HTML to a number of visible characters and keeps the markup valid: tags are kept and not counted, the
    # elements open at the cut are closed, an entity is one character and is never split.
    #
    # It reads the markup, it does not clean it: what is unsafe in the input is unsafe in the result.
    # `Util.truncate_html` is the entry point.
    struct HtmlTruncator
      # Elements without a closing tag.
      VOID_ELEMENTS = %w[area base br col embed hr img input link meta param source track wbr]

      # Elements whose text is code or styles, never visible text.
      RAW_TEXT_ELEMENTS = %w[script style]

      # The longest entity body read as one character (`&CounterClockwiseContourIntegral;` is the longest name).
      MAX_ENTITY_SIZE = 32

      enum Kind
        # One visible character, or one entity.
        Visible
        # An opening tag of an element that has a closing tag.
        Open
        Close
        # Markup that opens and closes nothing: a void or self-closing tag, a comment, a doctype, a whole
        # `script` or `style` element.
        Other
      end

      record Token, start : Int32, size : Int32, kind : Kind, name : String = ""

      # Raised inside the scanner for markup that never ends (a tag, a comment, a `script` element).
      private class Unfinished < Exception
      end

      @chars : Array(Char)

      def initialize(@html : String)
        @chars = @html.chars
      end

      # The input unchanged when its visible text fits `length` or its markup is unfinished; otherwise at most
      # `length` visible characters, the omission included. `escape_omission` writes the omission HTML-escaped; it
      # still counts as the characters it shows.
      def truncate(length : Int32, omission : String, escape_omission : Bool = false) : String
        tokens = scan
        return @html if tokens.count(&.kind.visible?) <= length

        budget = Math.max(length - omission.size, 0)
        cut(tokens, budget, escape_omission ? HTML.escape(omission) : omission)
      rescue Unfinished
        @html
      end

      private def cut(tokens : Array(Token), budget : Int32, omission : String) : String
        open = [] of String
        String.build do |io|
          tokens.each do |token|
            if token.kind.visible?
              break if budget == 0
              budget -= 1
            end
            write(io, token)
            track(open, token)
            break if budget == 0 && token.kind.visible?
          end
          io << omission
          open.reverse_each { |name| io << "</" << name << '>' }
        end
      end

      private def write(io : IO, token : Token) : Nil
        token.size.times { |offset| io << @chars[token.start + offset] }
      end

      # A closing tag closes its element and the ones left open inside it; one that matches nothing is ignored.
      private def track(open : Array(String), token : Token) : Nil
        case token.kind
        when .open?
          open << token.name
        when .close?
          if index = open.rindex(token.name)
            open.truncate(0, index)
          end
        end
      end

      private def scan : Array(Token)
        tokens = [] of Token
        index = 0
        while index < @chars.size
          token = token_at(index)
          tokens << token
          index += token.size
        end
        tokens
      end

      private def token_at(index : Int32) : Token
        case @chars[index]
        when '<' then markup_at(index)
        when '&' then Token.new(index, entity_size(index), Kind::Visible)
        else          Token.new(index, 1, Kind::Visible)
        end
      end

      private def markup_at(index : Int32) : Token
        return comment_at(index) if at?(index, "<!--")

        following = @chars[index + 1]?
        # `a < b`: a `<` that starts no tag is text
        return Token.new(index, 1, Kind::Visible) unless following && tag_start?(following)

        stop = tag_end(index)
        return Token.new(index, stop - index + 1, Kind::Other) if following.in?('!', '?')

        tag_at(index, stop, closing: following == '/')
      end

      private def tag_start?(char : Char) : Bool
        char.ascii_letter? || char.in?('/', '!', '?')
      end

      private def tag_at(index : Int32, stop : Int32, closing : Bool) : Token
        name = name_at(index + (closing ? 2 : 1))
        size = stop - index + 1
        return Token.new(index, size, Kind::Close, name) if closing
        return Token.new(index, size, Kind::Other) if VOID_ELEMENTS.includes?(name) || @chars[stop - 1] == '/'
        return Token.new(index, raw_text_end(name, stop + 1) - index + 1, Kind::Other) if RAW_TEXT_ELEMENTS.includes?(name)

        Token.new(index, size, Kind::Open, name)
      end

      private def name_at(index : Int32) : String
        String.build do |io|
          while (char = @chars[index]?) && (char.ascii_alphanumeric? || char.in?('-', ':'))
            io << char.downcase
            index += 1
          end
        end
      end

      private def comment_at(index : Int32) : Token
        stop = index + 4
        until stop >= @chars.size || at?(stop, "-->")
          stop += 1
        end
        raise Unfinished.new if stop >= @chars.size

        Token.new(index, stop + 3 - index, Kind::Other)
      end

      # The index of the `>` that ends the tag starting at `index`; a `>` inside a quoted attribute value does not.
      private def tag_end(index : Int32) : Int32
        quote = nil
        (index + 1).upto(@chars.size - 1) do |position|
          char = @chars[position]
          if quote
            quote = nil if char == quote
          elsif char.in?('"', '\'')
            quote = char
          elsif char == '>'
            return position
          end
        end
        raise Unfinished.new
      end

      # The index of the `>` that ends the `</name>` closing the raw text element whose text starts at `index`.
      private def raw_text_end(name : String, index : Int32) : Int32
        closing = "</#{name}"
        while index < @chars.size
          return tag_end(index) if at?(index, closing) && !name_char?(@chars[index + closing.size]?)
          index += 1
        end
        raise Unfinished.new
      end

      private def name_char?(char : Char?) : Bool
        !char.nil? && (char.ascii_alphanumeric? || char == '-')
      end

      # ASCII case-insensitive: tag names are.
      private def at?(index : Int32, text : String) : Bool
        text.each_char_with_index do |expected, offset|
          actual = @chars[index + offset]?
          return false unless actual && actual.downcase == expected
        end
        true
      end

      # How many characters the entity at `index` takes (`&amp;`, `&#169;`, `&#xA9;`); 1 for a bare `&`.
      private def entity_size(index : Int32) : Int32
        position = index + 1
        position += 1 if @chars[position]? == '#'
        start = position
        while (char = @chars[position]?) && char.ascii_alphanumeric? && position - start < MAX_ENTITY_SIZE
          position += 1
        end
        position > start && @chars[position]? == ';' ? position - index + 1 : 1
      end
    end
  end
end
