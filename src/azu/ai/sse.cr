module Azu
  module AI
    # The `data` of each event in a provider's event stream. Both formats say in the JSON what an event is, so its name,
    # id and comments are skipped.
    class ServerEvents
      # The longest line and the longest stream that are read.
      MAX_LINE = 1024 * 1024
      MAX      = 64 * 1024 * 1024

      def initialize(@io : IO)
        @data = [] of String
        @read = 0
      end

      # The next event's data; nil at the end. An event that was not finished by an empty line is dropped, as a stream
      # that broke off inside it has.
      def next? : String?
        while line = @io.gets(MAX_LINE, chomp: false)
          @read += line.bytesize
          raise Unusable.new("The answer is too long to read") if @read > MAX || (line.bytesize >= MAX_LINE && !line.ends_with?('\n'))
          text = line.chomp
          if text.empty?
            next if @data.empty?
            event = @data.join('\n')
            @data.clear
            return event
          end
          @data << text.lchop("data:").lchop(' ') if text.starts_with?("data:")
        end
      end
    end
  end
end
