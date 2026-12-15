require "html"

module Azu
  module Helpers
    # Cuts HTML to a number of visible characters and keeps the markup valid: tags are kept and not counted, the
    # elements open at the cut are closed, an entity is one character and is never split.
    #
    # It reads the markup as a browser does where that decides what is text (quoted attribute values, comments,
    # `script` and the other elements whose content is not markup) and does not clean it: what is unsafe in the
    # input is unsafe in the result. `Util.truncate_html` is the entry point.
    class HtmlTruncator
      # Elements without a closing tag. Only these are closed by `/>`: a browser ignores it on any other HTML
      # element.
      VOID_ELEMENTS = %w[area base br col embed hr img input link meta param source track wbr]

      # Elements whose content is not markup (code, styles, or text a browser does not parse as tags). They are
      # kept whole and their content is not counted.
      OPAQUE_ELEMENTS = %w[script style textarea title xmp iframe noembed noframes]

      # The longest entity body read as one character (`&CounterClockwiseContourIntegral;` is the longest name).
      MAX_ENTITY_SIZE = 32

      enum Kind
        # Visible text: a run of characters, or one entity.
        Text
        # An opening tag of an element that has a closing tag.
        Open
        Close
        # Markup that opens and closes nothing: a void tag, a comment, a doctype, a whole opaque element.
        Other
      end

      # `visible` is how many characters of the length the token takes; a text run has as many as its size.
      record Token, start : Int32, size : Int32, visible : Int32, kind : Kind, name : String = ""

      private enum ScriptText
        Plain
        # After `<!--`.
        Commented
        # After `<script` inside `<!--`.
        Nested
      end

      @chars : Array(Char)
      @open = [] of String
      @open_count = Hash(String, Int32).new(0)

      def initialize(@html : String)
        @chars = @html.chars
      end

      # The input unchanged when its visible text fits `length`; otherwise `length - omission.size` visible
      # characters (none when the omission is that long), the omission, and the closing tags.
      # `escape_omission` writes the omission HTML-escaped; it still counts as the characters it shows.
      def truncate(length : Int32, omission : String, escape_omission : Bool = false) : String
        tokens = scan
        return @html if tokens.sum(&.visible) <= length

        budget = Math.max(length - omission.size, 0)
        cut(tokens, budget, escape_omission ? HTML.escape(omission) : omission)
      end

      # The cut is right after the last character kept, so the tags that follow it are not written.
      private def cut(tokens : Array(Token), budget : Int32, omission : String) : String
        String.build do |io|
          tokens.each do |token|
            if token.visible > budget
              write(io, token.start, budget)
              break
            end
            write(io, token.start, token.size)
            track(token)
            budget -= token.visible
            break if budget == 0 && token.kind.text?
          end
          io << omission
          @open.reverse_each { |name| io << "</" << name << '>' }
        end
      end

      private def write(io : IO, start : Int32, size : Int32) : Nil
        size.times { |offset| io << @chars[start + offset] }
      end

      # A closing tag closes its element and the ones left open inside it; one that matches nothing is ignored.
      private def track(token : Token) : Nil
        case token.kind
        when .open?
          @open << token.name
          @open_count[token.name] += 1
        when .close?
          return if @open_count[token.name] == 0
          while name = @open.pop?
            @open_count[name] -= 1
            break if name == token.name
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
        when '&' then Token.new(index, entity_size(index), 1, Kind::Text)
        else          text_at(index)
        end
      end

      private def text_at(index : Int32) : Token
        stop = index + 1
        while (char = @chars[stop]?) && char != '<' && char != '&'
          stop += 1
        end
        Token.new(index, stop - index, stop - index, Kind::Text)
      end

      private def markup_at(index : Int32) : Token
        return comment_at(index) if at?(index, "<!--")
        return cdata_at(index) if at?(index, "<![cdata[")

        following = @chars[index + 1]?
        # `a < b`: a `<` that starts no tag is text
        return Token.new(index, 1, 1, Kind::Text) unless following && tag_start?(following)

        stop = tag_end(index)
        return other(index, stop) if following.in?('!', '?')

        tag_at(index, stop, closing: following == '/')
      end

      private def tag_start?(char : Char) : Bool
        char.ascii_letter? || char.in?('/', '!', '?')
      end

      private def tag_at(index : Int32, stop : Int32, closing : Bool) : Token
        name = name_at(index + (closing ? 2 : 1))
        return Token.new(index, stop - index + 1, 0, Kind::Close, name) if closing
        return other(index, stop) if VOID_ELEMENTS.includes?(name)
        return other(index, opaque_end(name, stop + 1)) if OPAQUE_ELEMENTS.includes?(name)

        Token.new(index, stop - index + 1, 0, Kind::Open, name)
      end

      # Markup from `index` to `stop`, both included.
      private def other(index : Int32, stop : Int32) : Token
        Token.new(index, stop - index + 1, 0, Kind::Other)
      end

      # Lower case, and only characters that are safe to write back in a closing tag.
      private def name_at(index : Int32) : String
        String.build do |io|
          while (char = @chars[index]?) && (char.ascii_alphanumeric? || char.in?('-', ':', '_', '.'))
            io << char.downcase
            index += 1
          end
        end
      end

      # A comment ends at `-->` or `--!>`; `<!-->` and `<!--->` are whole comments. One that never ends takes the
      # rest of the input, as in a browser.
      private def comment_at(index : Int32) : Token
        stop = index + 4
        return other(index, stop) if @chars[stop]? == '>'
        return other(index, stop + 1) if at?(stop, "->")

        while stop < @chars.size
          return other(index, stop + 2) if at?(stop, "-->")
          return other(index, stop + 3) if at?(stop, "--!>")
          stop += 1
        end
        other(index, last)
      end

      private def cdata_at(index : Int32) : Token
        stop = index + 9
        while stop < @chars.size
          return other(index, stop + 2) if at?(stop, "]]>")
          stop += 1
        end
        other(index, last)
      end

      # The index of the `>` that ends the tag starting at `index`, or of the last character when the tag never
      # ends (a browser drops such a tag). A quote opens a value only where a value starts, after `=`; a `>`
      # inside a quoted value does not end the tag.
      private def tag_end(index : Int32) : Int32
        quote = nil
        value_starts = false
        (index + 1).upto(last) do |position|
          char = @chars[position]
          if quote
            quote = nil if char == quote
          elsif char == '>'
            return position
          elsif value_starts && char.in?('"', '\'')
            quote = char
            value_starts = false
          elsif !char.ascii_whitespace?
            value_starts = char == '='
          end
        end
        last
      end

      # The index of the last character of the opaque element whose content starts at `index`: the `>` of its
      # closing tag, or the end of the input when there is none.
      private def opaque_end(name : String, index : Int32) : Int32
        return script_end(index) if name == "script"

        closing = "</#{name}"
        while index < @chars.size
          return tag_end(index) if tag_at?(index, closing)
          index += 1
        end
        last
      end

      # Script text has the states a browser gives it: after `<!--` a nested `<script>` has its own `</script>`,
      # which does not end the element.
      private def script_end(index : Int32) : Int32
        state = ScriptText::Plain
        while index < @chars.size
          return tag_end(index) if !state.nested? && tag_at?(index, "</script")
          state = script_state(state, index)
          index += 1
        end
        last
      end

      private def script_state(state : ScriptText, index : Int32) : ScriptText
        if state.plain?
          return at?(index, "<!--") ? ScriptText::Commented : state
        end
        return ScriptText::Plain if at?(index, "-->")
        if state.commented?
          return tag_at?(index, "<script") ? ScriptText::Nested : state
        end

        tag_at?(index, "</script") ? ScriptText::Commented : state
      end

      # Whether the tag `text` (`</style`, `<script`) is at `index`: the name must end there.
      private def tag_at?(index : Int32, text : String) : Bool
        return false unless at?(index, text)
        char = @chars[index + text.size]?
        char.nil? || char.ascii_whitespace? || char.in?('/', '>')
      end

      # ASCII case-insensitive: tag names are.
      private def at?(index : Int32, text : String) : Bool
        text.each_char_with_index do |expected, offset|
          actual = @chars[index + offset]?
          return false unless actual && actual.downcase == expected
        end
        true
      end

      private def last : Int32
        @chars.size - 1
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
