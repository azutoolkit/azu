module Azu
  module AI
    # An event stream that asks *prompt* and sends the answer as it is written:
    #
    # * `start`, at once: with its id the browser can say that it connects again
    # * `text`, with `{"text": "..."}`: the next piece
    # * `done`: the answer is complete
    # * `failed`, with `{"reason": "...", "message": "..."}`, see `Progress`
    #
    # ```
    # def call : Azu::Response::EventStream
    #   Azu::AI.events(ask_request.question, system: "Be brief.")
    # end
    # ```
    #
    # The page closes its `EventSource` on `done` and `failed`: it would connect again otherwise. A browser that connects
    # again by itself after the connection broke gets `failed` with the reason `interrupted`, so nothing is asked twice.
    #
    # When the reader leaves, the call to the provider is stopped. That is noticed at the next piece or *heartbeat*.
    def self.events(prompt : String | Array(Message), *, system : String? = nil, model : String? = nil, effort : String? = nil,
                    max_tokens : Int32? = nil, key : String? = nil, heartbeat : Time::Span = 5.seconds) : Response::EventStream
      request = request(prompt, system, model, effort, max_tokens)
      parent = RequestContext.current?
      Response::EventStream.new(heartbeat: heartbeat) do |source|
        if source.last_event_id
          source.send(failed("interrupted", "The connection was interrupted. Ask again."))
        else
          under(parent) { send_answer(request, key, source) }
        end
      end
    end

    private def self.send_answer(request : Request, key : String?, source : Response::EventStream::Source) : Nil
      handle = Handle.new
      source.send("{}", event: "start", id: "1")
      # Ends the call while the model is still silent; the source closes when the response is over.
      Azu.spawn_scoped("azu-ai-reader") do
        while source.sleep(1.hour)
        end
        handle.stop
      end
      write(request, key, handle) do |text|
        source.send(Response::EventStream::Event.json({text: text}, event: "text", id: "1")) || handle.stop
      end
      source.send("{}", event: "done", id: "1")
    rescue Stopped
      # Nobody reads it any more.
    rescue ex
      log_failure(ex)
      source.send(failed(*Progress.explain(ex)))
    end

    private def self.failed(reason : String, message : String) : Response::EventStream::Event
      Response::EventStream::Event.json({reason: reason, message: message}, event: "failed", id: "1")
    end
  end
end
