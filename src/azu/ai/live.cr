module Azu
  module AI
    # How often a component is told about new text.
    LIVE_INTERVAL = 100.milliseconds

    # Asks *prompt* for the component of *socket* and sends it a `Progress` as the answer is written, at most every 100 ms
    # and each with the whole text so far:
    #
    # ```
    # event def ask(question : String) : Nil
    #   Azu::AI.stream(socket, question, system: "Be brief.")
    # end
    #
    # def handle_info(message : Azu::PubSub::Message, socket : Azu::Spark::Socket) : Nil
    #   Azu::AI::Progress.from?(message).try { |progress| self.answer = progress.text }
    # end
    # ```
    #
    # A component has one answer at a time: asking again stops the one before. So do `stop` on the task, and the end
    # of the component, and with it the call to the provider.
    def self.stream(socket : Spark::Socket, prompt : String | Array(Message), *, system : String? = nil, model : String? = nil,
                    effort : String? = nil, max_tokens : Int32? = nil, key : String? = nil) : Spark::Task
      request = request(prompt, system, model, effort, max_tokens)
      parent = RequestContext.current?
      socket.start("azu-ai") do |task|
        under(parent) { Live.new(task).run { |handle, live| write(request, key, handle) { |text| live << text } } }
      end
    end

    # One answer on its way to a component.
    private class Live
      def initialize(@task : Spark::Task)
        @text = IO::Memory.new
        @sent = 0
      end

      def <<(text : String) : Nil
        @text << text
      end

      def run(& : Handle, Live -> Answer) : Nil
        handle = Handle.new
        @task.on_stop { handle.stop }
        done = ::Channel(Nil).new
        Azu.spawn_scoped("azu-ai-live") { report(done) }
        begin
          yield handle, self
          done.close
          tell(Progress::State::Done)
        rescue Stopped
          # The component is gone, or asked something else.
        rescue ex
          done.close
          AI.log_failure(ex)
          tell(Progress::State::Failed, *Progress.explain(ex))
        ensure
          done.close
        end
      end

      private def report(done : ::Channel(Nil)) : Nil
        loop do
          select
          when done.receive?
            break
          when timeout(LIVE_INTERVAL)
            tell(Progress::State::Writing) if @text.size > @sent
          end
        end
      end

      private def tell(state : Progress::State, reason : String? = nil, message : String? = nil) : Nil
        @sent = @text.size
        @task.send(Progress.new(@text.to_s, state, reason, message).to_json, Progress::TOPIC)
      end
    end
  end
end
