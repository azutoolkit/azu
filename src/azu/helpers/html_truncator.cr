require "html"

module Azu
  module Helpers
    # Cuts HTML to a number of visible characters and keeps the markup valid: tags are kept and not counted, the
    # elements open at the cut are closed, an entity is one character and is never split.
    #
    # Where it decides what is text, it follows the HTML tokenizer a browser uses (where a tag ends, where a
    # comment or a `script` ends), because a cut that a browser reads as inside a tag or a script breaks the
    # page. It does not clean the markup: what is unsafe in the input is unsafe in the result.
    # `Util.truncate_html` is the entry point.
    class HtmlTruncator
      # Elements without a closing tag. Only these are closed by `/>`: a browser ignores it on any other HTML
      # element.
      VOID_ELEMENTS = %w[area base br col embed hr img input link meta param source track wbr]

      # Elements whose content is not markup (code, styles, or text a browser does not parse as tags). They are
      # kept whole and their content is not counted.
      OPAQUE_ELEMENTS = %w[script style textarea title xmp iframe noembed noframes noscript plaintext]

      # Elements of another vocabulary, with rules of their own (`/>` closes any element, CDATA sections). They
      # are kept whole and their content is not counted. Not followed: HTML inside `foreignObject`.
      FOREIGN_ELEMENTS = %w[svg math]

      # Opening one of these closes a `p` left open.
      private CLOSES_PARAGRAPH = %w[
        address article aside blockquote details div dl fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6
        header hgroup main menu nav ol p pre section table ul
      ]

      # The elements an opening tag closes when they were left open right before it (their closing tag is
      # optional).
      IMPLIED_END = CLOSES_PARAGRAPH.to_h { |name| {name, %w[p]} }.merge({
        "li"     => %w[li],
        "dt"     => %w[dt dd],
        "dd"     => %w[dt dd],
        "tr"     => %w[td th tr],
        "td"     => %w[td th],
        "th"     => %w[td th],
        "option" => %w[option],
      })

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

      # Where the tokenizer is inside a tag. A quote opens a value only in `BeforeValue`.
      private enum TagState
        Name
        BeforeAttribute
        Attribute
        AfterAttribute
        BeforeValue
        Unquoted
        DoubleQuoted
        SingleQuoted

        def quoted? : Bool
          double_quoted? || single_quoted?
        end
      end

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
        length = Math.max(length, 0)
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
          close_implied(token.name)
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

      private def close_implied(name : String) : Nil
        return unless closed = IMPLIED_END[name]?
        while (top = @open.last?) && closed.includes?(top)
          @open.pop
          @open_count[top] -= 1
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
        return other(index, comment_end(index)) if at?(index, "<!--")

        case markup_kind(index)
        when :text    then Token.new(index, 1, 1, Kind::Text)
        when :bogus   then other(index, bogus_end(index))
        when :closing then Token.new(index, tag_end(index) - index + 1, 0, Kind::Close, name_at(index + 2))
        else               opening_at(index, tag_end(index))
        end
      end

      # What the `<` at `index` starts: a tag needs a letter after `<` or `</`; `<!`, `<?` and `</` before
      # anything else start what a browser reads as a comment up to the next `>`; any other `<` is text (`a < b`).
      private def markup_kind(index : Int32) : Symbol
        following = @chars[index + 1]?
        return :text unless following
        return :opening if following.ascii_letter?
        return :bogus if following.in?('!', '?')
        return :text unless following == '/'

        @chars[index + 2]?.try(&.ascii_letter?) ? :closing : :bogus
      end

      private def opening_at(index : Int32, stop : Int32) : Token
        name = name_at(index + 1)
        return other(index, stop) if VOID_ELEMENTS.includes?(name)
        return other(index, opaque_end(name, stop + 1)) if OPAQUE_ELEMENTS.includes?(name)
        if FOREIGN_ELEMENTS.includes?(name)
          return other(index, self_closed?(stop) ? stop : foreign_end(name, stop + 1))
        end

        Token.new(index, stop - index + 1, 0, Kind::Open, name)
      end

      private def self_closed?(stop : Int32) : Bool
        @chars[stop] == '>' && @chars[stop - 1] == '/'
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

      # The index of the last character of the comment at `index`. It ends at `-->` or `--!>`; `<!-->` and
      # `<!--->` are whole comments; one that never ends takes the rest of the input, as in a browser.
      private def comment_end(index : Int32) : Int32
        stop = index + 4
        return stop if @chars[stop]? == '>'
        return stop + 1 if at?(stop, "->")

        while stop < @chars.size
          return stop + 2 if at?(stop, "-->")
          return stop + 3 if at?(stop, "--!>")
          stop += 1
        end
        last
      end

      # The index of the next `>`: where `<!doctype …>`, `<?…>` and `</ …>` end, whatever they hold.
      private def bogus_end(index : Int32) : Int32
        index.upto(last) { |position| return position if @chars[position] == '>' }
        last
      end

      # The index of the `>` that ends the tag starting at `index`, or of the last character when the tag never
      # ends (a browser drops such a tag). A `>` inside a quoted attribute value does not end the tag.
      private def tag_end(index : Int32) : Int32
        state = TagState::Name
        (index + 1).upto(last) do |position|
          char = @chars[position]
          return position if char == '>' && !state.quoted?
          state = tag_state(state, char)
        end
        last
      end

      private def tag_state(state : TagState, char : Char) : TagState
        case state
        in .double_quoted?    then char == '"' ? TagState::BeforeAttribute : state
        in .single_quoted?    then char == '\'' ? TagState::BeforeAttribute : state
        in .before_value?     then value_state(char)
        in .unquoted?         then space?(char) ? TagState::BeforeAttribute : state
        in .name?             then separator?(char) ? TagState::BeforeAttribute : state
        in .before_attribute? then separator?(char) ? state : TagState::Attribute
        in .attribute?, .after_attribute?
          attribute_state(char)
        end
      end

      private def attribute_state(char : Char) : TagState
        return TagState::AfterAttribute if space?(char)
        return TagState::BeforeAttribute if char == '/'

        char == '=' ? TagState::BeforeValue : TagState::Attribute
      end

      private def value_state(char : Char) : TagState
        case char
        when '"'  then TagState::DoubleQuoted
        when '\'' then TagState::SingleQuoted
        else           space?(char) ? TagState::BeforeValue : TagState::Unquoted
        end
      end

      # HTML's white space: not every character Unicode calls one.
      private def space?(char : Char) : Bool
        char.in?(' ', '\t', '\n', '\f', '\r')
      end

      private def separator?(char : Char) : Bool
        space?(char) || char == '/'
      end

      # The index of the last character of the opaque element whose content starts at `index`: the `>` of its
      # closing tag, or the end of the input when there is none.
      private def opaque_end(name : String, index : Int32) : Int32
        return last if name == "plaintext"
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

      # The index of the last character of the foreign element (`svg`, `math`) whose content starts at `index`:
      # the `>` of the closing tag that matches it, elements of the same name inside it counted.
      private def foreign_end(name : String, index : Int32) : Int32
        opening = "<#{name}"
        closing = "</#{name}"
        depth = 1
        while index < @chars.size
          stop = foreign_markup_end(index)
          depth += foreign_depth(index, stop, opening, closing)
          return stop if depth == 0
          index = stop + 1
        end
        last
      end

      # The index of the last character of what starts at `index` inside a foreign element: a comment, a CDATA
      # section, a tag, or one character of text.
      private def foreign_markup_end(index : Int32) : Int32
        return index unless @chars[index] == '<'
        return comment_end(index) if at?(index, "<!--")
        return cdata_end(index) if at?(index, "<![cdata[")

        case markup_kind(index)
        when :text  then index
        when :bogus then bogus_end(index)
        else             tag_end(index)
        end
      end

      private def foreign_depth(index : Int32, stop : Int32, opening : String, closing : String) : Int32
        return -1 if tag_at?(index, closing)
        return 1 if tag_at?(index, opening) && !self_closed?(stop)

        0
      end

      private def cdata_end(index : Int32) : Int32
        stop = index + 9
        while stop < @chars.size
          return stop + 2 if at?(stop, "]]>")
          stop += 1
        end
        last
      end

      # Whether the tag `text` (`</style`, `<script`) is at `index`: the name must end there.
      private def tag_at?(index : Int32, text : String) : Bool
        return false unless at?(index, text)
        char = @chars[index + text.size]?
        char.nil? || separator?(char) || char == '>'
      end

      # ASCII case-insensitive, as tag names are: `İ` is not `i`.
      private def at?(index : Int32, text : String) : Bool
        text.each_char_with_index do |expected, offset|
          actual = @chars[index + offset]?
          return false unless actual
          actual = actual.downcase if actual.ascii_uppercase?
          return false unless actual == expected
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
