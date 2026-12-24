# A model that uses the app's own tools: `require "azu/ai/assistant"`. It loads azu/ai and azu/mcp.
require "./ai"
require "../mcp/mcp"
require "./assistant/turn"
require "./assistant/state"
require "./assistant/toolbox"

module Azu
  module AI
    class Configuration
      # How far an assistant may go for one question.
      property limits : Assistant::Limits = Assistant::Limits.new
      # Remembers which decisions were used. With several servers give it a shared one (`Cache::RedisStore`): with the
      # default a decision could be used once on each. It must count atomically, as the memory and Redis stores do.
      getter decisions : Cache::Store { Cache::MemoryStore.new(max_size: 10_000, default_ttl: nil) }
      setter decisions : Cache::Store?

      def check_boot!(strict : Bool) : Nil
        previous_def
        return if !strict || @decisions
        ::Log.for("azu.ai").warn do
          "Decisions on an assistant's calls are counted in this process only: with several servers set config.ai.decisions to a Cache::RedisStore"
        end
      end
    end

    # A conversation with a model that may call endpoints of this app (`mcp_tool`) for a person.
    #
    # ```
    # helper = Azu::AI::Assistant.new(for: principal!, context: context, tools: ["expenses_submit", "expenses_get"],
    #   system: "You file expenses.")
    # turn = helper.ask("File my lunch, 12.50")
    # turn.text
    # ```
    #
    # The endpoints see an `Auth::Agent` that acts for the person, with the person's roles and permissions: contracts,
    # access rules and policies hold as for any request, and what is `humans_only!` is no tool at all. A tool that needs a
    # person's yes (`mcp_tool confirm: true`, or named in *confirm*) does not run before `decide`:
    #
    # ```
    # if turn.waiting?
    #   turn.pending  # show these calls, with their arguments
    #   turn.question # comes back with the person's answer
    #   save(helper.to_json)
    # end
    #
    # helper = Azu::AI::Assistant.from_json(saved, for: principal!, context: context)
    # turn = helper.decide(question, approve: true)
    # ```
    #
    # Keep the JSON on the server: whoever can change it decides what is called. What the model writes and what the tools
    # give it is untrusted: a text among it can talk the model into a call. Name few tools, and let a person confirm those
    # that move money, delete or send something out.
    #
    # One question at a time: an assistant is not for several fibers at once.
    #
    # See docs/reference/api/ai.md.
    class Assistant
      Log = ::Log.for("azu.ai")

      @toolbox : Toolbox
      @state : State
      # Calls the person allowed that have not run yet, by their place in the turn.
      @allowed = Set(Int32).new
      @limits : Limits
      @key : String?
      @steps = 0
      @ran = 0
      @tokens_in = 0_i64
      @tokens_out = 0_i64
      @started = Clock.instant

      # Begins a conversation. *for* is the person who asks, *context* their request (what their sign-in is checked with,
      # see `Principal#valid?`), *tools* the names of the tools the model may use, *confirm* those of them a person must
      # allow besides the ones that say so themselves. *id* is how the endpoints see the agent. In a run's step the
      # assistants are told apart by the order they are made in; give a *key* where that order can change on a retry.
      def initialize(*, for person : Auth::Principal, tools : Array(String), system : String? = nil, confirm : Array(String) = [] of String,
                     context : HTTP::Server::Context? = nil, app : App = App.default, id : String = "assistant",
                     model : String? = nil, effort : String? = nil, max_tokens : Int32? = nil, limits : Limits? = nil,
                     key : String? = nil)
        config = AI.config
        @key = key || Assistant.step_key
        unless (unknown = confirm - tools).empty?
          raise ArgumentError.new("confirm names #{unknown.join(", ")}, not among the tools")
        end
        @toolbox = Toolbox.new(app, person, id, context, tools)
        @limits = limits || config.limits
        @state = State.new(person.id, config.provider.to_s, model || config.model, system.presence, effort || config.effort,
          max_tokens || config.max_tokens, Toolbox.specs(app, tools), confirm)
      end

      # Goes on with a conversation `to_json` gave, for the same person and with the same provider; anybody else gets
      # `Refused`. The model, the instructions and the tools are those it began with.
      def self.from_json(json : String | IO, *, for person : Auth::Principal, context : HTTP::Server::Context? = nil,
                         app : App = App.default, id : String = "assistant", limits : Limits? = nil, key : String? = nil) : Assistant
        state = State.from_json(json)
        raise Refused.new("This conversation belongs to another person") unless state.person == person.id
        unless state.provider == AI.config.provider.to_s
          raise Refused.new("This conversation began with #{state.provider}, and only that provider can go on with it")
        end
        new(state, Toolbox.new(app, person, id, context, state.tools.map(&.[0])), limits || AI.config.limits, key)
      end

      protected def initialize(@state : State, @toolbox : Toolbox, @limits : Limits, key : String?)
        @key = key || Assistant.step_key
      end

      # Two assistants of one step may ask the same: the second must not get the first one's kept answers.
      protected def self.step_key : String?
        {% if Azu.has_constant?("Runs") %}
          Runs.current?.try { |step| "assistant-#{step.next_number}" }
        {% end %}
      end

      # Everything needed to go on later. It holds what was said and what the tools gave.
      def to_json(json : JSON::Builder) : Nil
        @state.to_json(json)
      end

      # The tools that were asked for since the last question: also after an error, when there is no `Turn`.
      def calls : Array(Call)
        @state.calls.dup
      end

      # Asks, and lets the model use its tools until it is done, waits for a person or reaches a limit. The block is given
      # each call before it runs. A decision that is still open is taken as a no.
      #
      # Raises what `AI.ask` raises. The tools that ran by then did run: see `calls`, and `resume` to go on.
      def ask(question : String, & : Call ->) : Turn
        raise ArgumentError.new("The question has no text") if question.blank?
        drop_open_calls
        @state.calls = [] of Call
        @state.messages << Message.user(question)
        run { |call| yield call }
      end

      def ask(question : String) : Turn
        ask(question) { }
      end

      # The person's answer to the calls that wait, under the name the `Turn` gave as `question`. With yes they run exactly
      # as they were shown; with no the model is told so. Raises `Refused` for another question than the one that waits,
      # for one that is too old and for one that was answered already.
      def decide(question : String, *, approve : Bool, & : Call ->) : Turn
        waiting = @state.question
        raise Refused.new("Nothing waits for this decision") unless waiting && waiting == question
        raise Refused.new("The decision came too late: ask again") if Clock.now.to_unix - @state.asked_at > @limits.decision_time.total_seconds
        @toolbox.check_person
        raise Refused.new("This was decided already") unless first_decision?(question)
        @state.question = nil
        each_open do |call, index|
          next @allowed << index if approve
          settle(call, index, "The person said no to this call. Do not try it again unless they ask for it.", Call::Outcome::Declined)
        end
        run { |call| yield call }
      end

      def decide(question : String, *, approve : Bool) : Turn
        decide(question, approve: approve) { }
      end

      # Counted before anything runs. A store that cannot count (nil) refuses. In a run's step the retry of the step that
      # decided is the same decision, not a second one.
      private def first_decision?(question : String) : Bool
        count = -> { AI.config.decisions.increment("azu:ai:decision:#{question}", 1, @limits.decision_time + 1.hour) }
        {% if Azu.has_constant?("Runs") %}
          Runs.memo("ai-decision:#{question}") { count.call == 1 }
        {% else %}
          count.call == 1
        {% end %}
      end

      # Goes on after a limit or an error, with the limits counted anew. While a decision is awaited it gives that again.
      def resume(& : Call ->) : Turn
        raise ArgumentError.new("Nothing was asked yet") if @state.messages.empty?
        run { |call| yield call }
      end

      def resume : Turn
        resume { }
      end

      private def run(& : Call ->) : Turn
        return turn(:waiting) if @state.question
        @steps = @ran = 0
        @tokens_in = @tokens_out = 0_i64
        @started = Clock.instant
        loop do
          if !@state.open_calls.empty?
            limit = run_tools { |call| yield call }
            return turn(:limited, limit) if limit
            return ask_person if each_open_index.present?
            @state.answer(@state.results.compact)
          elsif @state.messages.last.role.assistant?
            return turn(:finished)
          elsif limit = reached
            return turn(:limited, limit)
          elsif step.finished?
            return turn(:finished)
          end
        end
      end

      # Which limit does not allow another step.
      private def reached : String?
        return "time" if Clock.instant - @started >= @limits.time
        return "tokens" if @tokens_in + @tokens_out >= @limits.tokens
        "steps" if @steps >= @limits.steps
      end

      # One request to the model. An answer that is of no use is not kept, so the conversation can go on from before it.
      private def step : Stop
        request = Request.new(@state.model, @state.messages.dup, @state.system, effort: @state.effort, max_tokens: @state.max_tokens,
          tools: @state.tools.map(&.[1]))
        client = AI.config.client
        reply = LLM.call(model: request.model, prompt: request, key: @key.try { |key| "#{key}:#{LLM.digest(request)}" }) do |call|
          client.ask(request).tap { |given| call.tokens(given.answer.tokens_in, given.answer.tokens_out) }
        end
        @steps += 1
        @tokens_in += reply.answer.tokens_in
        @tokens_out += reply.answer.tokens_out
        accept(reply)
        reply.stop
      end

      private def accept(reply : Reply) : Nil
        usable = reply.stop.tool_use? && !reply.calls.empty?
        # After its tools have run a model may have nothing to add.
        silent = reply.stop.finished? && reply.answer.text.blank?
        return if silent && !@state.calls.empty?
        AI.check(reply) unless usable
        calls = usable ? reply.calls : [] of ToolCall
        @state.messages << Message.new(Message::Role::Assistant, reply.answer.text, calls, raw: reply.raw)
        @state.results = Array(ToolResult?).new(calls.size, nil)
        calls.each { |call| @state.calls << describe(call) }
      end

      # Runs the calls that may run, one after another, and gives the limit that ended it.
      private def run_tools(& : Call ->) : String?
        each_open do |call, index|
          next if needs_person?(call) && !@allowed.includes?(index)
          return "calls" if @ran >= @limits.calls
          return "time" if Clock.instant - @started >= @limits.time
          @toolbox.check_person
          yield describe(call)
          @ran += 1
          use(call, index)
        end
        nil
      end

      private def use(call : ToolCall, index : Int32) : Nil
        arguments = call.arguments
        tool = tool_of(call)
        if tool.nil?
          text, error = "There is no tool #{call.name}", true
        elsif arguments.nil?
          text, error = "The arguments of #{call.name} must be a JSON object", true
        else
          text, error = remember(index) { @toolbox.call(tool, arguments) }
        end
        @allowed.delete(index)
        settle(call, index, cut(text), error ? Call::Outcome::Failed : Call::Outcome::Ok)
        # The name is the app's own, never one the model made up.
        Log.info { "An assistant called #{tool.try(&.name) || "an unknown tool"}: #{error ? "failed" : "ok"}" }
      end

      # In a run's step a call that has ended is not made again when the step is retried.
      private def remember(index : Int32, & : -> {String, Bool}) : {String, Bool}
        {% if Azu.has_constant?("Runs") %}
          Runs.memo("ai-tool:#{LLM.digest({@key, @state.person, @state.messages, index})}") { yield }
        {% else %}
          yield
        {% end %}
      end

      private def cut(text : String) : String
        return text if text.size <= @limits.result_size
        "#{text[0, @limits.result_size]}\n[Cut off here: these are the first #{@limits.result_size} of #{text.size} characters.]"
      end

      private def ask_person : Turn
        @state.question = Random::Secure.urlsafe_base64(16)
        @state.asked_at = Clock.now.to_unix
        turn(:waiting)
      end

      private def needs_person?(call : ToolCall) : Bool
        tool = tool_of(call)
        return false if tool.nil? || call.arguments.nil?
        tool.confirm? || @state.confirm.includes?(tool.name)
      end

      private def tool_of(call : ToolCall) : MCP::Tool?
        @state.tool_name(call.name).try { |name| @toolbox[name] }
      end

      private def drop_open_calls : Nil
        return if @state.open_calls.empty?
        each_open { |call, index| settle(call, index, "This was not run: the person asked something else.", Call::Outcome::Dropped) }
        @state.answer(@state.results.compact)
        @allowed.clear
      end

      private def settle(call : ToolCall, index : Int32, text : String, outcome : Call::Outcome) : Nil
        @state.results[index] = ToolResult.new(call.id, text, !outcome.ok?)
        @state.calls[@state.calls.size - @state.results.size + index] = describe(call, outcome, text)
      end

      private def describe(call : ToolCall, outcome = Call::Outcome::Open, text : String? = nil) : Call
        tool = tool_of(call)
        name = tool.try(&.name) || call.name
        Call.new(name, tool.try(&.options.title) || name, call.arguments || {} of String => JSON::Any, outcome, text)
      end

      private def each_open_index : Iterator(Int32)
        (0...@state.results.size).each.select { |index| @state.results[index].nil? }
      end

      private def each_open(& : ToolCall, Int32 ->) : Nil
        calls = @state.open_calls
        each_open_index.to_a.each { |index| yield calls[index], index }
      end

      private def turn(state : Turn::State, limit : String? = nil) : Turn
        pending = [] of Call
        each_open { |call, _| pending << describe(call) } if state.waiting?
        Turn.new(state, @state.text, calls, pending, @state.question, limit, @tokens_in, @tokens_out)
      end
    end
  end
end
