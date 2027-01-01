require "http"
require "string_scanner"

module Azu
  module Contract
    # How a contract shows a value: enough to see why it did not hold, without what lets somebody in. The
    # counterexample goes to the log in every environment, and a client chose much of what is in it.
    #
    # The types that carry a request have a form of their own, without headers, query or body. Any other value is shown
    # as its `inspect`, in which `Inspected` filters the secrets. Showing a value never raises, as it runs around calls
    # whose contract holds too.
    module Shown
      extend self

      # A longer text is cut.
      SIZE = 4_000
      # How many entries of a collection are shown, and how deep collections and request contracts go.
      ENTRIES = 20
      DEPTH   =  4

      # *value*, or `[FILTERED]` under a name that looks like a secret.
      def named(name : String, value) : String
        LogText.safe(field(name, value, 0), SIZE)
      rescue
        "[not shown]"
      end

      def of(value : HTTP::Server::Context, depth : Int32 = 0) : String
        "HTTP::Server::Context(#{target(value.request)})"
      end

      def of(value : HTTP::Request, depth : Int32 = 0) : String
        "HTTP::Request(#{target(value)})"
      end

      def of(value : HTTP::Server::Response, depth : Int32 = 0) : String
        "HTTP::Server::Response(#{value.status_code})"
      end

      def of(value : Params, depth : Int32 = 0) : String
        "Azu::Params"
      end

      def of(value : HTTP::Headers, depth : Int32 = 0) : String
        "HTTP::Headers(#{names(value.map(&.first))})"
      end

      def of(value : HTTP::Cookies, depth : Int32 = 0) : String
        "HTTP::Cookies(#{names(value.map(&.name))})"
      end

      def of(value : HTTP::Cookie, depth : Int32 = 0) : String
        "HTTP::Cookie(#{names([value.name])})"
      end

      def of(value : URI::Params, depth : Int32 = 0) : String
        "URI::Params(#{names(value.map(&.first).uniq!)})"
      end

      # A request contract: each field under its own name.
      def of(value : Request, depth : Int32 = 0) : String
        depth < DEPTH ? fields(value, depth + 1) : "..."
      end

      def of(value : Array(T) | Deque(T), depth : Int32 = 0) : String forall T
        {% if T.union_types.all? { |type| type <= Number || type <= String || type <= Bool || type <= Char || type <= Symbol || type <= Nil } %}
          Inspected.filter(value.inspect)
        {% else %}
          "[#{entries(value, depth) { |entry| of(entry, depth + 1) }}]"
        {% end %}
      end

      def of(value : Set, depth : Int32 = 0) : String
        "Set{#{entries(value, depth) { |entry| of(entry, depth + 1) }}}"
      end

      def of(value : Hash, depth : Int32 = 0) : String
        "{#{entries(value, depth) { |(key, entry)| "#{of(key, depth + 1)} => #{keyed(key, entry, depth + 1)}" }}}"
      end

      def of(value : Tuple, depth : Int32 = 0) : String
        "{#{entries(value, depth) { |entry| of(entry, depth + 1) }}}"
      end

      def of(value : NamedTuple, depth : Int32 = 0) : String
        shown = [] of String
        value.each { |key, entry| shown << "#{key}: #{field(key.to_s, entry, depth + 1)}" } if depth < DEPTH
        "{#{shown.join(", ")}}"
      end

      def of(value, depth : Int32 = 0) : String
        Inspected.filter(value.inspect)
      end

      private def field(name : String, value, depth : Int32) : String
        name.matches?(Env::SENSITIVE) ? Env::REDACTED : of(value, depth)
      end

      private def keyed(key : String | Symbol, value, depth : Int32) : String
        field(key.to_s, value, depth)
      end

      private def keyed(key, value, depth : Int32) : String
        of(value, depth)
      end

      private def entries(list, depth : Int32, &) : String
        return "..." if depth >= DEPTH

        shown = [] of String
        list.each do |entry|
          break if shown.size == ENTRIES
          shown << yield entry
        end
        shown << "... #{list.size - ENTRIES} more" if list.size > ENTRIES
        shown.join(", ")
      end

      private def target(request : HTTP::Request) : String
        "#{LogText.safe(request.method, 20)} #{Redaction.path(request.resource)}"
      end

      private def names(list : Array(String)) : String
        list.first(ENTRIES).join(", ") { |name| LogText.safe(name, 100).inspect }
      end

      private def fields(value : T, depth : Int32) : String forall T
        {% if T.module? || T.abstract? || T.union? %}
          # The type of the variable does not say which fields there are.
          Inspected.filter(value.inspect)
        {% else %}
          shown = [] of String
          {% for ivar in T.instance_vars %}
            shown << "@{{ ivar.name }}=#{field({{ ivar.name.stringify }}, value.@{{ ivar.name }}, depth)}"
          {% end %}
          "#{T.name}(#{shown.join(", ")})"
        {% end %}
      end
    end

    # The text of an `inspect` without its secrets. What has a secret-looking name (`@token="..."`, `password: "..."`,
    # `"Cookie" => [...]`) is replaced whole, however deep it goes. So is what looks like a credential anywhere in the
    # text, also within a string: an `Authorization` or a `Cookie` header, a `name=value` pair, the password of an address.
    module Inspected
      extend self

      # A text without any of these has nothing to filter: the words of `Env::SENSITIVE`, also those it takes only as a
      # whole word, and the marks of a credential.
      SUSPECT = /#{Env::SENSITIVE}|KEY|SESSION|PWD|PASS|SID|OTP|PIN|CVV|CVC|SSN|CARD|BEARER|BASIC|DPOP|:\/\/|@RESOURCE=/i

      STRING = /"(?:[^"\\]|\\.)*+(?:"|\z)/m
      CHAR   = /'(?:[^'\\]|\\[^'u]|\\'|\\u[^']*)'/
      REGEX  = /\/(?:[^\/\\\r\n]|\\.)*+\/[imx]*+(?=[\s,)\]}>]|\z)/
      NAME   = /[A-Za-z_][\w-]*+[?!]?/
      OTHER  = /[^"'A-Za-z_]+|./m
      # What stands between a name and its value: `@name=1`, `name: 1`, `"name" => 1`.
      BEFORE_VALUE = /=(?![=>~])|:\s+|\s*=>\s*/

      OPENING = {'(' => ')', '[' => ']', '{' => '}', '<' => '>'}

      SCHEME = /\b(Bearer|Basic|DPoP)\s+[\w.~+\/=-]+/i
      # A header's value goes on to the end of its line, which an `inspect` writes as `\r\n`, or to the end of the string.
      # A bracket starts a value that is no header's text: `{cookie: [1, 2], id: 1}`.
      HEADER = /\b((?:Proxy-)?Authorization|(?:Set-)?Cookie)(\s*+:\s*+)(?![\[{(<#:])(?:="[^"]*+"|[^\\"\r\n]|\\[^rn])++/i
      # `password=abc`, `"password": "a b"`: the name with what follows it, and the value. The quotes of a text within an
      # `inspect` are escaped.
      PAIR  = /([\w-]++)(?:\\?["'])?\s*+(?:=>|=(?!>)|:(?!:))\s*+(?!\[FILTERED\])/
      VALUE = /\\"(?:\\\\\\"|[^\\"]|\\[^"])*+(?:\\?"|\z)|"(?:[^"\\]|\\.)*+(?:"|\z)|'[^']*+(?:'|\z)|[^\s,;&"'\\]++/m
      # The target of a request that another object holds.
      RESOURCE = /(@resource=)"((?:[^"\\]|\\.)*+)"?/m
      # The start of `scheme://user:password@host` at the end of a text that was cut.
      CUT_ADDRESS = /(:\/\/[^:\/@\s]*+:)[^\s@]*+\z/

      def filter(text : String) : String
        text = text.scrub
        if cut = text.bytesize > Shown::SIZE
          text = text[0, Shown::SIZE]
        end
        if text.matches?(SUSPECT)
          text = credentials(named(headers(text)))
          text = text.sub(CUT_ADDRESS, "\\1#{Env::REDACTED}") if cut
        end
        cut ? "#{text}..." : text
      end

      # Without the values behind secret-looking names. It follows strings and brackets, so a value may hold anything.
      private def named(text : String) : String
        scanner = StringScanner.new(text)
        String.build(text.bytesize) do |io|
          until scanner.eos?
            if name = scanner.scan(STRING) || scanner.scan(NAME)
              io << name
              next unless between = scanner.scan(BEFORE_VALUE)
              io << between
              if name.strip('"').matches?(Env::SENSITIVE)
                skip_value(scanner)
                io << Env::REDACTED
              elsif pattern = scanner.scan(REGEX)
                io << pattern
              end
            else
              io << (scanner.scan(CHAR) || scanner.scan(OTHER))
            end
          end
        end
      end

      # First: a comma ends a value of an `inspect`, and not one of a header.
      private def headers(text : String) : String
        text.gsub(HEADER, "\\1\\2#{Env::REDACTED}")
      end

      private def credentials(text : String) : String
        text = Env.redact_url(text).gsub(SCHEME, "\\1 #{Env::REDACTED}")
        text = text.gsub(RESOURCE) { |_, match| "#{match[1]}#{Redaction.path(match[2]).inspect}" }
        pairs(text)
      end

      # Goes on right after the name of a pair that is shown: its value may hold another.
      private def pairs(text : String) : String
        scanner = StringScanner.new(text)
        String.build(text.bytesize) do |io|
          until scanner.eos?
            unless pair = scanner.scan(PAIR)
              io << (scanner.scan(/[\w-]++/) || scanner.scan(/[^\w-]++/))
              next
            end
            io << pair
            io << Env::REDACTED if scanner[1].matches?(Env::SENSITIVE) && scanner.skip(VALUE)
          end
        end
      end

      # Goes past one value: to the comma after it, or to the bracket that closes what it is in.
      private def skip_value(scanner : StringScanner) : Nil
        scanner.skip(REGEX)
        closing = [] of Char
        until scanner.eos?
          next if scanner.skip(STRING) || scanner.skip(CHAR) || scanner.skip(/=>|->|[^"'(){}\[\]<>,=-]+/)

          char = scanner.peek(1)[0]
          return if closing.empty? && char.in?(',', ')', ']', '}', '>')
          scanner.skip(/./m)
          if opened = OPENING[char]?
            closing << opened
          elsif char == closing.last?
            closing.pop
          end
        end
      end
    end
  end
end
