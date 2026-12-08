require "http/web_socket"

module Azu
  abstract class Channel
    # WebSocket protocol that refuses messages above a size limit while they are still being
    # read, so a hostile peer cannot make the server buffer an unbounded message.
    class BoundedProtocol < HTTP::WebSocket::Protocol
      class MessageTooBig < IO::Error
      end

      # The most a control frame (ping, pong, close) may carry (RFC 6455, 5.5).
      MAX_CONTROL_PAYLOAD = 125

      def initialize(io : IO, @max_size : Int32)
        super(io, sync_close: false)
        @received = 0
        @write_lock = Mutex.new
      end

      # Every frame goes through here. The connection's writer, the pong and the close echo the reading fiber
      # sends, and `reject_oversized` are different fibers: one frame is written at a time. A control frame
      # longer than the protocol allows (a long close reason) is cut rather than sent invalid.
      def send(data : Bytes, opcode : Opcode, flags : Flags = Flags::FINAL, flush : Bool = true) : Nil
        data = control_payload(data) if data.size > MAX_CONTROL_PAYLOAD && (opcode.close? || opcode.ping? || opcode.pong?)
        @write_lock.synchronize { super(data, opcode, flags, flush) }
      end

      def receive(buffer : Bytes) : PacketInfo
        info = super
        return info if info.opcode.close? || info.opcode.ping? || info.opcode.pong?

        @received += info.size
        reject_oversized if @received > @max_size
        @received = 0 if info.final
        info
      end

      # The first 125 bytes, ending on a character boundary: a close reason has to stay valid UTF-8.
      private def control_payload(data : Bytes) : Bytes
        size = MAX_CONTROL_PAYLOAD
        while size > 0 && data[size] & 0xc0 == 0x80
          size -= 1
        end
        data[0, size]
      end

      private def reject_oversized : NoReturn
        close(HTTP::WebSocket::CloseCode::MessageTooBig, "message too big")
        raise MessageTooBig.new("WebSocket message exceeds #{@max_size} bytes")
      end
    end
  end
end
