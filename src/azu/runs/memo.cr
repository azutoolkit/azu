module Azu
  module Runs
    class Configuration
      # How long `Runs.memo` keeps a step's answers after the last one was written. A run that is still retrying a
      # step after this long calls again. Set it above your longest run.
      property memo_ttl : Time::Span = 30.days
    end

    # The block's answer, computed once per run, step and `key`: inside a run's step the first attempt stores it
    # (as JSON, in the runs store) and a retried attempt gets it back without running the block. Outside a step the
    # block just runs. Use it around a call that costs money or must not happen twice, such as a model call
    # (`Azu::LLM.call` does) or a charge:
    #
    # ```
    # class Summarize
    #   def perform(input : Ticket, context : JoobQPro::Workflows::ActivityContext) : String
    #     summary = Azu::Runs.memo("summary") { model.summarize(input.body) }
    #     post(summary) # if this raises, the retry posts the same summary without asking the model again
    #     summary
    #   end
    # end
    # ```
    #
    # T must round-trip through JSON (`to_json` and `T.from_json`). An exception is not stored: the next attempt
    # runs the block again. Two calls with the same key in one step share one answer.
    def self.memo(key : String, & : -> T) : T forall T
      memo_fetch(key) { yield }[0]
    end

    # :nodoc: The answer and whether it was replayed from an earlier attempt.
    def self.memo_fetch(key : String, & : -> T) : Tuple(T, Bool) forall T
      context = current? || return {yield, false}
      field = "#{context.step}:#{key}"
      redis_key = memo_key(context.run_id)
      if stored = store.redis.hget(redis_key, field)
        return {Memo(T).from_json(stored.to_s).value, true}
      end
      value = yield
      store.redis.hset(redis_key, field, Memo(T).new(value).to_json)
      store.redis.expire(redis_key, config.memo_ttl.total_seconds.to_i)
      {value, false}
    end

    # :nodoc: Where a run's memoized answers are kept: one hash per run, a field per step and key.
    def self.memo_key(run_id : String) : String
      store.key("azu-memo", run_id)
    end

    # :nodoc:
    struct Memo(T)
      include JSON::Serializable
      getter value : T

      def initialize(@value : T)
      end
    end
  end
end
