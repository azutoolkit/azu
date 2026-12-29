module Azu
  module CQL
    # :nodoc:
    #
    # A request body that has arrived: `Middleware` reads it before it opens the request's transaction. Read inside, each
    # client that stalls in the middle of an upload would hold a database connection for as long as the server waits for
    # it, and as many of them as the pool has connections would stop every request that needs one.
    #
    # Up to `MEMORY` bytes are kept in memory, the rest in a temp file that has no name any more. It reads no more than
    # the limit (`hygiene.max_body_size` when it is set, else what the parameters could take: `upload.max_request_size`)
    # and one byte: that byte is what a body over the limit is refused for (413). An endpoint that reads a larger body
    # itself gets the rest from the connection.
    class ReceivedBody < IO
      MEMORY = 1_048_576_i64

      def self.read(body : IO, & : IO ->) : Nil
        room = limit + 1
        head = IO::Memory.new
        in_memory = Math.min(MEMORY, room)
        return yield head.rewind if IO.copy(body, head, in_memory) < in_memory

        room -= in_memory
        return yield new([head.rewind, body] of IO) if room.zero?

        spooled do |file|
          whole = IO.copy(body, file, room) < room
          file.rewind
          yield new(whole ? [head.rewind, file] of IO : [head.rewind, file, body] of IO)
        end
      end

      private def self.limit : Int64
        config = Azu.current_config
        (config.hygiene.max_body_size || Math.max(config.upload.max_request_size, config.upload.max_file_size)).to_i64
      end

      private def self.spooled(& : ::File ->) : Nil
        upload = Azu.current_config.upload
        upload.prepare
        file = ::File.tempfile("azu_body_", nil, dir: upload.temp_dir)
        begin
          file.delete
          yield file
        ensure
          file.close
        end
      end

      def initialize(@parts : Array(IO))
      end

      def read(slice : Bytes) : Int32
        return 0 if slice.empty?
        while part = @parts.first?
          count = part.read(slice)
          return count if count > 0
          @parts.shift
        end
        0
      end

      # What the current part has buffered: the multipart parser scans it ahead of reading
      def peek : Bytes?
        while part = @parts.first?
          data = part.peek
          return data if data.nil? || !data.empty?
          @parts.shift
        end
        Bytes.empty
      end

      def write(slice : Bytes) : NoReturn
        raise IO::Error.new("A request body is read only")
      end
    end
  end
end
