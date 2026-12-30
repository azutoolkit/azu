module Azu
  # Reads one SQL statement without running it: is it a single statement that only reads, and if not, what is wrong and
  # where. What the dashboard's SQL editor sends goes through here first; nothing is parsed further than words, quotes,
  # comments and parentheses, so whether a table exists is the database's to say.
  #
  # `statement` is the text without its comments: what this class took for a comment never reaches the database, which may
  # read comments differently.
  class SQLCheck
    # What is wrong, and where: `offset` and `size` in characters, nil when the place is not known.
    record Problem, message : String, offset : Int32? = nil, size : Int32 = 1

    enum Kind
      Word
      Number
      Text        # a string
      Name        # a quoted name
      Placeholder # a value that was never given
      Symbol
    end

    record Token, kind : Kind, text : String, offset : Int32 do
      def word?(name : String) : Bool
        kind.word? && text.compare(name, case_insensitive: true) == 0
      end
    end

    READS = %w[select with explain]
    # Statements that change something, wherever they stand: PostgreSQL takes a write inside `WITH`, and `SELECT ... INTO`
    # makes a table there and a file on MySQL.
    WRITES = %w[insert update delete drop alter create truncate grant revoke attach detach pragma vacuum copy call do replace merge lock into]

    getter tokens = [] of Token
    getter? comments = false

    # `dialect` is `DatabaseAdapter#dialect`: what counts as a quote, a comment or a placeholder depends on it.
    def initialize(sql : String, @dialect : String = "")
      @chars = sql.chars
      @at = 0
      @unread = nil.as(Problem?)
      scan
      while @tokens.last?.try { |token| token.kind.symbol? && token.text == ";" }
        @tokens.pop
      end
    end

    # Why the statement may not run, or nil.
    def problem : Problem?
      write_problem || placeholder_problem || parenthesis_problem
    end

    # Why the text is not one statement that only reads, or nil.
    def write_problem : Problem?
      @unread || opening_problem || second_statement_problem || write_word_problem
    end

    # The statement alone, without comments and closing semicolons. Offsets into it are offsets into the text given.
    def statement : String
      return "" unless last = @tokens.last?
      @chars[0, last.offset + last.text.size].join
    end

    # Whether the statement begins with SELECT or WITH, so that EXPLAIN can go before it.
    def query? : Bool
      @tokens.first?.try { |token| token.word?("select") || token.word?("with") } || false
    end

    # The words and names of the statement, without quotes.
    def names : Array(Token)
      @tokens.select { |token| token.kind.word? || token.kind.name? }
    end

    private def opening_problem : Problem?
      first = @tokens.first?
      return Problem.new("Write a statement first") unless first
      return if READS.any? { |word| first.word?(word) }
      Problem.new("Only SELECT, WITH and EXPLAIN run here: this editor reads and never writes", first.offset, first.text.size)
    end

    private def second_statement_problem : Problem?
      return unless index = @tokens.index { |token| token.kind.symbol? && token.text == ";" }
      second = @tokens[index + 1]
      Problem.new("One statement at a time: a second one starts here", second.offset, second.text.size)
    end

    private def write_word_problem : Problem?
      @tokens.each_with_index do |token, index|
        next unless token.kind.word? && WRITES.includes?(token.text.downcase)
        next if index > 0 && @tokens[index - 1].text == "."                       # a column: `doors.lock`
        next if token.word?("replace") && @tokens[index + 1]?.try(&.text.==("(")) # the function
        return Problem.new("#{token.text.upcase} changes or locks data, and this editor only reads. If it is a name, put it in quotes", token.offset, token.text.size)
      end
    end

    private def placeholder_problem : Problem?
      return unless token = @tokens.find(&.kind.placeholder?)
      Problem.new("#{token.text} stands for a value: write the value in its place", token.offset, token.text.size)
    end

    private def parenthesis_problem : Problem?
      open = [] of Token
      @tokens.each do |token|
        next unless token.kind.symbol?
        case token.text
        when "(" then open << token
        when ")" then return Problem.new("This parenthesis closes nothing", token.offset) unless open.pop?
        end
      end
      open.last?.try { |token| Problem.new("This parenthesis is never closed", token.offset) }
    end

    private def scan : Nil
      while @unread.nil? && (char = @chars[@at]?)
        if char.whitespace?
          @at += 1
        elsif comment?
          blank_comment
        else
          read_token(char)
        end
      end
    end

    private def comment? : Bool
      follows?("--") || follows?("/*") || (@dialect == "mysql" && follows?("#"))
    end

    private def follows?(text : String) : Bool
      text.each_char.with_index.all? { |char, index| @chars[@at + index]? == char }
    end

    # PostgreSQL alone nests `/* */`, but a comment is taken out either way: what is left is read as code.
    private def blank_comment : Nil
      @comments = true
      start = @at
      if follows?("/*")
        @at += 2
        until follows?("*/") || @at >= @chars.size
          @at += 1
        end
        return @unread = Problem.new("This comment is never closed", start, 2) if @at >= @chars.size
        @at += 2
      else
        until @at >= @chars.size || @chars[@at] == '\n'
          @at += 1
        end
      end
      (start...@at).each { |index| @chars[index] = ' ' unless @chars[index] == '\n' }
    end

    private def read_token(char : Char) : Nil
      if closing = closing_quote(char)
        read_quoted(char, closing)
      elsif char.letter? || char == '_'
        read_word
      elsif char.ascii_number?
        add(Kind::Number, take { |other| other.alphanumeric? || other == '.' })
      elsif placeholder?(char)
        add(Kind::Placeholder, take { |other| other.alphanumeric? || other == '_' })
      elsif char == '$' && @dialect == "postgres"
        @unread = Problem.new("Write text in single quotes here, not between dollar signs", @at)
      else
        add(Kind::Symbol, 1)
      end
    end

    private def closing_quote(char : Char) : Char?
      case char
      when '\'', '"' then char
      when '`'       then char unless @dialect == "postgres"
      when '['       then ']' if @dialect == "sqlite"
      end
    end

    # A name's or a string's end is a quote that is not doubled. A backslash escapes the quote on MySQL and in
    # PostgreSQL's E'...'.
    private def read_quoted(char : Char, closing : Char) : Nil
      escapes = backslash_escapes?(char)
      finish = @at + 1
      loop do
        case @chars[finish]?
        when nil
          return @unread = Problem.new("This #{char} is never closed", @at)
        when closing
          break unless closing != ']' && @chars[finish + 1]? == closing
          finish += 1
        when '\\'
          finish += 1 if escapes
        end
        finish += 1
      end
      text = char == '\'' || (char == '"' && @dialect == "mysql")
      add(text ? Kind::Text : Kind::Name, finish - @at + 1)
    end

    private def backslash_escapes?(char : Char) : Bool
      return char != '`' if @dialect == "mysql"
      before = @tokens.last?
      char == '\'' && @dialect == "postgres" && !before.nil? && before.word?("e") && before.offset == @at - 1
    end

    private def read_word : Nil
      add(Kind::Word, take { |other| other.alphanumeric? || other == '_' || other == '$' })
    end

    private def placeholder?(char : Char) : Bool
      following = @chars[@at + 1]?
      case @dialect
      when "postgres" then char == '$' && !following.nil? && following.ascii_number?
      when "sqlite"   then char == '?' || (char.in?(':', '@', '$') && !following.nil? && (following.letter? || following == '_'))
      else                 char == '?'
      end
    end

    # How many characters from here on belong to the token, its first one included.
    private def take(& : Char -> Bool) : Int32
      size = 1
      while (char = @chars[@at + size]?) && yield(char)
        size += 1
      end
      size
    end

    private def add(kind : Kind, size : Int32) : Nil
      @tokens << Token.new(kind, @chars[@at, size].join, @at)
      @at += size
    end
  end
end
