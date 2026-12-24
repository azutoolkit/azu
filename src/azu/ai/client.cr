require "http/client"
require "./handle"
require "./sse"

module Azu
  module AI
    # Asks a model and gives back what it said. `Http` is the real one; specs install a `Fake`.
    abstract class Client
      abstract def ask(request : Request) : Reply

      # Asks and gives each piece of the text to the block as it is written; the reply has all of it. *handle* can stop
      # it. A client that does not override this gives the whole answer as one piece.
      def stream(request : Request, handle : Handle, & : String ->) : Reply
        handle.check
        reply = ask(request)
        handle.tokens_in, handle.tokens_out = reply.answer.tokens_in, reply.answer.tokens_out
        handle.check
        yield reply.answer.text unless reply.answer.text.empty?
        reply
      end
    end

    # What a streamed answer has said so far. One subclass per wire format; pure, so specs check it without a connection.
    abstract class Reader
      # Whether the provider said that this was all.
      getter? ended = false

      def initialize(@model : String, @handle : Handle = Handle.new)
        @text = IO::Memory.new
        @stop = nil.as(Stop?)
      end

      # Takes an event and gives the text it adds. Raises what `JSON::Any` raises on one of another shape.
      abstract def read(event : JSON::Any) : String?

      # The data of the next event, as it came.
      def take(data : String) : String?
        return (@ended = true; nil) if data == "[DONE]"
        text = read(JSON.parse(data))
        # Not `presence`: a piece may be a blank line between two paragraphs.
        return if text.nil? || text.empty?
        @text << text
        text
      end

      # Everything together, when the stream is over. One that never said why it stopped has broken off.
      def reply : Reply
        stop = @stop || raise Unavailable.new("The answer broke off")
        Reply.new(Answer.new(@text.to_s, @model, @handle.tokens_in, @handle.tokens_out), stop)
      end

      private def tokens(input : Int64, output : Int64) : Nil
        @handle.tokens_in = input if input > 0
        @handle.tokens_out = output if output > 0
      end
    end

    # What a process that runs specs has until it installs a fake.
    class NoClient < Client
      def ask(request : Request) : Reply
        raise NotConfigured.new("No model is asked while specs run: install a fake with Azu::AI.fake { |request| \"...\" } " \
                                "(require \"azu/ai/testing\"), or set config.ai.client")
      end
    end
  end
end
