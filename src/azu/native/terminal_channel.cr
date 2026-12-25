require "./terminal"

module Azu
  module Native
    # A `Terminal` on a page. Subclass it to give it a route, and to choose what it runs.
    #
    # ```
    # class ShellChannel < Azu::Native::TerminalChannel
    #   ws "/terminal"
    #
    #   def start(columns : Int32, rows : Int32) : Azu::Native::Terminal
    #     Azu::Native::Terminal.new(directory: Path.home, columns: columns, rows: rows)
    #   end
    # end
    # ```
    #
    # The page connects with `?columns=120&rows=40`. Binary messages are the terminal's bytes, both ways. Text
    # messages are JSON:
    #
    # - page: `{"ack": 1}`, so many binary messages were drawn; `{"resize": [120, 40]}`
    # - app: `{"exit": 0}`, or `{"exit": null, "signal": "HUP"}`; `{"error": "..."}` when it did not start
    #
    # Without `ack` the output stops after `WINDOW` messages: a program that prints without end waits for the page
    # instead of filling memory.
    abstract class TerminalChannel < Azu::Channel
      # How many messages the page may still have to draw.
      WINDOW = 16
      # A terminal hands out 4 KB at a time. What gathers while the page is busy goes in one message, up to this size.
      MESSAGE_SIZE = 64 * 1024
      # Messages of input that wait for the program to read them. More are dropped, as a terminal does.
      MAX_INPUT = 1024

      private struct Message
        include JSON::Serializable
        getter ack : Int32?
        getter resize : {Int32, Int32}?
      end

      @terminal : Terminal?
      @unread = 0
      @drawn = ::Channel(Nil).new(1)
      @input = ::Channel(Bytes).new(MAX_INPUT)
      @output = ::Channel(Bytes).new(MESSAGE_SIZE // 4096)
      @left = false

      abstract def start(columns : Int32, rows : Int32) : Terminal

      def on_connect
        terminal = @terminal = start(size("columns", 80), size("rows", 24))
        spawn(name: "azu-native-terminal-input") { type(terminal) }
        spawn(name: "azu-native-terminal-output") { read(terminal) }
        spawn(name: "azu-native-terminal-show") { show(terminal) }
      rescue error : Native::Error
        send({error: error.message}.to_json)
        close(:policy_violation)
      end

      def on_binary(binary : Bytes)
        # typing must not hold up this fiber: an `ack` behind it may be what the program waits for
        select
        when @input.send(binary.dup)
        else
          LOG.warn { "A terminal's program reads no input: some was dropped" }
        end
      rescue ::Channel::ClosedError
      end

      def on_message(message : String)
        given = Message.from_json(message)
        given.ack.try { |messages| drawn(messages) }
        given.resize.try { |columns, rows| @terminal.try(&.resize(columns, rows)) }
      rescue error : JSON::ParseException | ArgumentError
        LOG.warn { "A terminal's page sent a message that means nothing (#{error.class})" }
      end

      def on_ping(message : String)
      end

      def on_pong(message : String)
      end

      def on_close(code : HTTP::WebSocket::CloseCode?, message : String?)
        @left = true
        @input.close
        @drawn.close
        @output.close
        @terminal.try(&.close)
      end

      private def size(name : String, default : Int32) : Int32
        (params[name]?.try(&.to_i?) || default).clamp(Terminal::SIZE)
      end

      private def drawn(messages : Int32) : Nil
        @unread = Math.max(0, @unread - Math.max(0, messages))
        select
        when @drawn.send(nil)
        else
        end
      rescue ::Channel::ClosedError
      end

      private def type(terminal : Terminal) : Nil
        while bytes = @input.receive?
          terminal.write(bytes)
        end
      end

      private def read(terminal : Terminal) : Nil
        terminal.each_output { |bytes| @output.send(bytes.dup) }
        @output.close
      rescue ::Channel::ClosedError
      end

      private def show(terminal : Terminal) : Nil
        while bytes = @output.receive?
          send(gathered(bytes))
          @unread += 1
          while @unread >= WINDOW && !@left
            @drawn.receive?
          end
          break if @left
        end
        return if @left
        status = terminal.wait
        send({exit: status.exit_code?, signal: status.exit_signal?.try(&.to_s)}.to_json)
        close
      end

      # *first*, and what else is there already.
      private def gathered(first : Bytes) : Bytes
        message = IO::Memory.new
        message.write(first)
        while message.size < MESSAGE_SIZE
          select
          when more = @output.receive?
            more ? message.write(more) : break
          else
            break
          end
        end
        message.to_slice
      end
    end
  end
end
