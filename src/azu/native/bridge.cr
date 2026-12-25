require "json"
require "socket"

module Azu
  module Native
    # The shell cannot do this, or there is no shell.
    class Unsupported < Error
    end

    # The shell tried and could not.
    class Failed < Error
    end

    class TimeoutError < Error
    end

    # The shell is gone; the app is stopping.
    class Disconnected < Error
      def initialize(message = "The desktop shell has closed")
        super
      end
    end

    # Carries native calls to the desktop shell and its events back, one JSON object per line:
    #
    # - app: `{"id": 1, "call": "dialog.open", "with": {...}}`
    # - shell: `{"id": 1, "ok": ...}` or `{"id": 1, "error": {"kind": "unsupported", "message": "..."}}`
    # - shell: `{"event": "menu", "data": {...}}`
    #
    # Nothing here names the shell's toolkit: whatever speaks these messages can be the shell.
    class Bridge
      # The longest line taken from the shell.
      MAX_LINE = 4 * 1024 * 1024

      private alias Answer = JSON::Any | Error
      alias Listener = JSON::Any ->

      @closed = false
      @last_id = 0_i64
      @lock = Mutex.new
      @writing = Mutex.new
      @waiting = {} of Int64 => ::Channel(Answer)

      # *on_event* is called in a fiber of its own for each event, *on_close* once.
      def initialize(@io : IO, @on_event : String, JSON::Any ->, @on_close : -> = -> { })
        spawn(name: "azu-native-bridge") { read }
      end

      def closed? : Bool
        @lock.synchronize { @closed }
      end

      # Asks the shell and waits for its answer; without *timeout* for as long as it takes, as for a dialog.
      def call(name : String, arguments, timeout : Time::Span?) : JSON::Any
        answers = ::Channel(Answer).new(1)
        id = register(answers)
        begin
          write({id: id, call: name, with: arguments})
          answer = receive(answers, name, timeout)
        ensure
          @lock.synchronize { @waiting.delete(id) }
        end
        answer.is_a?(Error) ? raise(answer) : answer
      end

      def close : Nil
        @io.close
      rescue IO::Error
      end

      private def register(answers : ::Channel(Answer)) : Int64
        @lock.synchronize do
          raise Disconnected.new if @closed
          @waiting[@last_id += 1] = answers
          @last_id
        end
      end

      private def receive(answers : ::Channel(Answer), name : String, timeout : Time::Span?) : Answer
        return answers.receive unless timeout
        select
        when answer = answers.receive
          answer
        when timeout(timeout)
          TimeoutError.new("The desktop shell did not answer #{name} within #{timeout.total_seconds} seconds")
        end
      end

      private def write(message) : Nil
        @writing.synchronize do
          message.to_json(@io)
          @io << '\n'
          @io.flush
        end
      rescue IO::Error
        raise Disconnected.new
      end

      private def read : Nil
        while line = @io.gets(MAX_LINE, chomp: true)
          take(line)
        end
      rescue IO::Error
      ensure
        disconnected
      end

      private def take(line : String) : Nil
        message = JSON.parse(line)
        if event = message["event"]?.try(&.as_s?)
          data = message["data"]? || JSON::Any.new(nil)
          spawn(name: "azu-native-event") { @on_event.call(event, data) }
        elsif id = message["id"]?.try(&.as_i64?)
          waiting = @lock.synchronize { @waiting.delete(id) }
          waiting.try &.send(answer(message))
        end
      rescue error : JSON::ParseException | TypeCastError
        LOG.error { "The desktop shell sent a line that is not a message (#{error.class})" }
      end

      private def answer(message : JSON::Any) : Answer
        return message["ok"]? || JSON::Any.new(nil) unless error = message["error"]?
        text = error["message"]?.try(&.as_s?) || "The desktop shell could not do this"
        error["kind"]?.try(&.as_s?) == "unsupported" ? Unsupported.new(text) : Failed.new(text)
      end

      private def disconnected : Nil
        waiting = @lock.synchronize do
          @closed = true
          @waiting.values.tap { @waiting.clear }
        end
        waiting.each &.send(Disconnected.new)
        close
        @on_close.call
      end
    end
  end
end
