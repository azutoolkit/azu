require "digest/sha256"
require "json"
require "./instrumentation"
require "./request_context"

module Azu
  # Model calls an application can account for. `LLM.call` runs the block that asks the model (`Azu::AI` or any
  # other client) and reports one `Instrumentation::LLMEvent`: the model, the SHA-256 of the prompt, the tokens, the time and
  # the outcome. The prompt's text and the answer are never recorded. Inside a run's step (`azu/runs`) the answer is
  # memoized with `Runs.memo`, so a retried step gets the same answer without paying for the call again.
  #
  # ```
  # summary = Azu::LLM.call(model: "claude-sonnet-5-6", prompt: prompt) do |call|
  #   reply = anthropic.messages(model: call.model, prompt: prompt)
  #   call.tokens(reply.usage.input_tokens, reply.usage.output_tokens)
  #   reply.text
  # end
  # ```
  module LLM
    # What the block knows about the call it makes, and the tokens it reports back.
    class Call
      getter model : String
      getter prompt_sha256 : String
      getter tokens_in : Int64? = nil
      getter tokens_out : Int64? = nil
      # Set by a block that ends the call on purpose by raising: it is reported as "stopped", not as an error.
      property? stopped = false

      def initialize(@model : String, @prompt_sha256 : String)
      end

      # The tokens the model counted, in and out.
      def tokens(input : Int, output : Int) : Nil
        @tokens_in = input.to_i64
        @tokens_out = output.to_i64
      end
    end

    # :nodoc: What a run step keeps of a call: the answer and its tokens.
    struct Recorded(T)
      include JSON::Serializable
      getter value : T
      getter tokens_in : Int64?
      getter tokens_out : Int64?

      def initialize(@value : T, @tokens_in : Int64?, @tokens_out : Int64?)
      end
    end

    # The SHA-256 of a prompt, as hex: a string as it is, anything else (a list of messages) as its JSON.
    def self.digest(prompt) : String
      Digest::SHA256.hexdigest(prompt.is_a?(String) ? prompt : prompt.to_json)
    end

    # Runs the block that calls `model` with `prompt` and returns its answer (T, which must round-trip through JSON
    # inside a run). `key` names the call for `Runs.memo` (default: the model and the prompt's digest, so the same
    # prompt in the same step is asked once); pass one of your own to ask the same prompt twice on purpose.
    # An exception is reported with its class name only (its message may quote the prompt) and raised again. A block left
    # with `break` or `return` is reported as "stopped", and nothing is kept of it.
    def self.call(model : String, prompt, key : String? = nil, & : Call -> T) : T forall T
      sha = digest(prompt)
      call = Call.new(model, sha)
      started = Time.instant
      ended = false
      begin
        recorded, replayed = remember(key || "llm:#{model}:#{sha}") do
          value = yield call
          Recorded(T).new(value, call.tokens_in, call.tokens_out)
        end
        ended = true
      rescue ex
        ended = true
        call.stopped? ? report(call, started, "stopped", nil, nil) : report(call, started, "error", ex.class.name, nil)
        raise ex
      ensure
        report(call, started, "stopped", nil, nil) unless ended
      end
      report(call, started, replayed ? "replayed" : "ok", nil, recorded)
      recorded.value
    end

    private def self.remember(key : String, & : -> Recorded(T)) : Tuple(Recorded(T), Bool) forall T
      {% if Azu.has_constant?("Runs") %}
        Runs.memo_fetch(key) { yield }
      {% else %}
        {yield, false}
      {% end %}
    end

    private def self.report(call : Call, started : Time::Instant, outcome : String, error : String?, recorded) : Nil
      return unless Instrumentation.llm?
      tokens_in = recorded.try(&.tokens_in) || call.tokens_in
      tokens_out = recorded.try(&.tokens_out) || call.tokens_out
      run_id, step = run_ids
      Instrumentation.report_llm(Instrumentation::LLMEvent.new(
        model: call.model, prompt_sha256: call.prompt_sha256, tokens_in: tokens_in, tokens_out: tokens_out,
        duration: Time.instant - started, outcome: outcome, error: error,
        request_id: RequestContext.current_id, run_id: run_id, step: step))
    end

    private def self.run_ids : Tuple(String?, String?)
      {% if Azu.has_constant?("Runs") %}
        context = Runs.current?
        {context.try(&.run_id), context.try(&.step)}
      {% else %}
        {nil, nil}
      {% end %}
    end
  end
end
