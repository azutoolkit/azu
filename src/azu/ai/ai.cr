require "../../azu"
require "./errors"
require "./message"
require "./client"
require "./http"
require "./configuration"
require "./anthropic"
require "./chat_completions"
require "./schema"
require "./progress"
require "./events"
require "./live"

module Azu
  # Asks a model: opt in with `require "azu/ai"`. `require "azu"` alone does not load it.
  #
  # ```
  # answer = Azu::AI.ask("Summarise this ticket: #{ticket}", system: "Two sentences, no greeting.")
  # answer.text
  #
  # triage = Azu::AI.ask(Triage, ticket, system: "You sort support tickets.") # an Azu::Request that passed its rules
  # triage.severity
  # ```
  #
  # Claude is asked over its Messages API; OpenAI, Gemini, Grok and servers of your own over Chat Completions
  # (`config.ai`). Every call goes through `Azu::LLM.call`: counted, by the digest of the prompt and never its text, and in
  # a step of a run not paid for twice. What a model writes is untrusted input, a typed answer included.
  #
  # See docs/reference/api/ai.md.
  module AI
    def self.config : Configuration
      Azu.current_config.ai
    end

    # Asks *prompt* (a text, or a conversation that ends with the user) and gives the answer. The options stand in for
    # `config.ai`'s for this call. *key* names the call inside a run's step, see `Azu::LLM.call`.
    def self.ask(prompt : String | Array(Message), *, system : String? = nil, model : String? = nil, effort : String? = nil,
                 max_tokens : Int32? = nil, key : String? = nil) : Answer
      perform(request(prompt, system, model, effort, max_tokens), key)
    end

    # Asks as `ask` does and gives the block each piece of the text as the model writes it; then the whole answer.
    #
    # ```
    # answer = Azu::AI.stream("Explain this invoice: #{invoice}") { |text| print text }
    # ```
    #
    # Leave the block with `break`, or call `stop` on the *handle* from another fiber, and the connection to the provider
    # is closed: `Handle#stop` raises `Stopped` here. An error can come after some of the text was given; `Declined` means
    # that text is to be thrown away. In a run's step that is retried the kept answer comes as one piece.
    def self.stream(prompt : String | Array(Message), *, system : String? = nil, model : String? = nil, effort : String? = nil,
                    max_tokens : Int32? = nil, key : String? = nil, handle : Handle = Handle.new, & : String ->) : Answer
      write(request(prompt, system, model, effort, max_tokens), key, handle) { |text| yield text }
    end

    private def self.write(request : Request, key : String?, handle : Handle, & : String ->) : Answer
      client = config.client
      given = false
      answer = LLM.call(model: request.model, prompt: request, key: key) do |call|
        reply = client.stream(request, handle) do |text|
          given = true
          yield text
        end
        call.tokens(handle.tokens_in, handle.tokens_out)
        check(reply)
        reply.answer
      rescue ex : Stopped
        call.stopped = true
        raise ex
      ensure
        # Also of an answer that was not finished: it is paid for.
        call.tokens(handle.tokens_in, handle.tokens_out) if handle.tokens_in > 0
      end
      yield answer.text unless given
      answer
    end

    # Asks for a *type*, an `Azu::Request`, and gives one that passed its `validate` rules. An answer that breaks them
    # is sent back once with what was wrong; the second one raises `Structured::Invalid`.
    def self.ask(type : T.class, prompt : String | Array(Message), *, system : String? = nil, model : String? = nil,
                 effort : String? = nil, max_tokens : Int32? = nil, key : String? = nil) : T forall T
      request = request(prompt, system, model, effort, max_tokens, Schema.strict(T), Schema.name(T))
      second = key.try { |name| "#{name}:second" }
      begin
        answer = perform(request, key)
      rescue SchemaFailed
        return corrected(T, request, second)
      end
      result = Structured.parse(T, answer.text)
      if value = result.value
        return value
      end
      request = request.continued(Message.assistant(answer.text), Message.user(correction(result.problems)))
      corrected(T, request, second)
    end

    # The last attempt at a typed answer: it is right or raises.
    private def self.corrected(type : T.class, request : Request, key : String?) : T forall T
      answer = perform(request, key) { |text| Structured.parse(T, text).value! }
      Structured.parse(T, answer.text).value!
    end

    private def self.perform(request : Request, key : String?) : Answer
      perform(request, key) { }
    end

    private def self.request(prompt, system, model, effort, max_tokens, schema = nil, schema_name = nil) : Request
      messages = prompt.is_a?(String) ? [Message.user(prompt)] : prompt
      Request.new(model || config.model, messages, system.presence, schema, schema_name, effort || config.effort, max_tokens || config.max_tokens)
    end

    private def self.correction(problems : Array(Structured::Problem)) : String
      String.build do |io|
        io << "That answer was not accepted:\n"
        problems.each { |problem| io << "- " << (problem.field.presence || "the whole answer") << ": " << problem.message << '\n' }
        io << "Answer again with the whole corrected JSON."
      end
    end

    # The answer that passed the block, which runs before a run's step keeps it: one the block refuses is asked for again
    # when the step is retried.
    private def self.perform(request : Request, key : String?, & : String ->) : Answer
      client = config.client
      LLM.call(model: request.model, prompt: request, key: key) do |call|
        reply = client.ask(request)
        answer = reply.answer
        # Before anything is refused: an answer that cannot be used was still paid for.
        call.tokens(answer.tokens_in, answer.tokens_out)
        check(reply)
        yield answer.text
        answer
      end
    end

    # :nodoc: Why the model stopped is looked at before what it wrote.
    def self.check(reply : Reply) : Nil
      case reply.stop
      in Stop::Declined     then raise Declined.new("The model declined to answer")
      in Stop::CutOff       then raise CutOff.new("The answer was cut off before it was finished: raise max_tokens or ask for less")
      in Stop::SchemaFailed then raise SchemaFailed.new("The model could not write an answer of the asked shape")
      in Stop::ToolUse      then raise Unusable.new("The model asked for a tool where none was offered")
      in Stop::Other        then raise Unusable.new("The model stopped for a reason this client does not know")
      in Stop::Finished
        raise Unusable.new("The model answered without any text") if reply.answer.text.blank?
      end
    end

    # :nodoc: A count of tokens, 0 when the provider does not say.
    def self.count(usage : JSON::Any?, name : String) : Int64
      usage.try(&.as_h?).try(&.[name]?).try(&.as_i64?) || 0_i64
    end
  end
end
