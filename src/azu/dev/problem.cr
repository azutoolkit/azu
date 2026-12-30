require "json"

module Azu
  module Dev
    # Why a statement or a snippet was not run, and where in it: lines and columns count from 1, `offset` and `length`
    # are in characters. The place is left out when it is not known. The dashboard's editor underlines it.
    struct Problem
      include JSON::Serializable

      getter error : String
      getter line : Int32?
      getter column : Int32?
      getter offset : Int32?
      getter length : Int32?
      # A name close to one that is not known.
      getter suggestion : String?

      def initialize(@error, text : String = "", offset : Int32? = nil, size : Int32 = 1, @suggestion = nil)
        return unless offset
        before = text[0, offset]
        @offset = offset
        @length = size
        @line = before.count('\n') + 1
        @column = offset - (before.rindex('\n') || -1)
      end

      # A problem a tool places by line and column. One past the end (what is missing there) is about the last letter.
      def self.at(error : String, text : String, line : Int32, column : Int32, size : Int32 = 1, suggestion : String? = nil) : Problem
        lines = text.lines(chomp: false)
        offset = line > lines.size ? text.size : lines.first(line - 1).sum(&.size) + column - 1
        last = text.rstrip.size - 1
        offset > last ? new(error, text, {last, 0}.max) : new(error, text, offset, size, suggestion)
      end
    end
  end
end
