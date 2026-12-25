require "./native"

module Azu
  module Native
    # A desktop shell for specs: it answers native calls as the spec says and records them. No window opens.
    #
    # ```
    # Azu::Native.fake do |shell|
    #   shell.answer("dialog.open") { ["/home/ada/notes.txt"] }
    #   Azu::Native::Dialog.open.should eq [Path["/home/ada/notes.txt"]]
    #   shell.calls.first.name.should eq "dialog.open"
    #   shell.emit("menu", {id: "new"})
    # end
    # ```
    #
    # A call without an answer is `Unsupported`, as in a shell that does not know it.
    class FakeShell
      record Call, name : String, arguments : JSON::Any

      getter calls = [] of Call

      def initialize(@io : IO)
        @answers = {} of String => JSON::Any -> String
        spawn(name: "azu-native-fake") { serve }
      end

      # Answers *call* with what the block returns.
      def answer(call : String, &block : JSON::Any -> _) : Nil
        @answers[call] = ->(arguments : JSON::Any) { %("ok":#{block.call(arguments).to_json}) }
      end

      # Lets *call* fail with `Failed`, as when the shell tried and could not.
      def fail(call : String, message : String) : Nil
        @answers[call] = ->(_arguments : JSON::Any) { failure("failed", message) }
      end

      def emit(event : String, data = nil) : Nil
        @io.puts({event: event, data: data}.to_json)
        @io.flush
      end

      # Ends as a shell that crashed: the app's calls fail with `Disconnected`.
      def close : Nil
        @io.close
      rescue IO::Error
      end

      private def serve : Nil
        while line = @io.gets
          take(JSON.parse(line))
        end
      rescue IO::Error
      end

      private def take(message : JSON::Any) : Nil
        call = Call.new(message["call"].as_s, message["with"])
        @calls << call
        spawn(name: "azu-native-fake-answer") { reply(message["id"].as_i64, call) }
      end

      private def reply(id : Int64, call : Call) : Nil
        answer = @answers[call.name]?
        outcome = answer ? answer.call(call.arguments) : failure("unsupported", "The fake shell has no answer for #{call.name}")
        @io.puts(%({"id":#{id},#{outcome}}))
        @io.flush
      rescue IO::Error
      end

      private def failure(kind : String, message : String) : String
        %("error":#{{kind: kind, message: message}.to_json})
      end
    end

    # Runs the block with a `FakeShell` in place of the desktop shell.
    def self.fake(& : FakeShell -> _)
      app, shell = UNIXSocket.pair
      listeners = @@lock.synchronize { @@listeners.transform_values(&.dup) }
      connect(app)
      fake = FakeShell.new(shell)
      begin
        yield fake
      ensure
        disconnect
        fake.close
        @@lock.synchronize { @@listeners = listeners }
      end
    end
  end
end
