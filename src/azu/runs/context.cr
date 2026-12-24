module Azu
  module Runs
    # What a running step knows about its run: `Runs.current` inside an activity's `perform`.
    struct Context
      getter run_id : String
      getter step : String
      getter attempt : Int32
      getter actor : Actor?
      getter activity : JoobQPro::Workflows::ActivityContext
      @numbers = Numbers.new

      def initialize(@run_id, @step, @attempt, @actor, @activity)
      end

      # The request that started the run, else `run_<id>`: what the step's log lines and queries are tagged with.
      def request_id : String
        actor.try(&.request_id) || "run_#{run_id}"
      end

      # Tells the engine the step is alive (for a step declared with `heartbeat:`).
      def heartbeat : Nil
        activity.heartbeat
      end

      # True once the run was cancelled: a long step should stop.
      def cancel_requested? : Bool
        activity.cancel_requested?
      end

      # :nodoc: 1, 2, 3 ... in this attempt: tells apart what a step does several times, the same on a retry.
      def next_number : Int32
        @numbers.next
      end

      # Stable across attempts: use it to make an outside effect happen once.
      def dedupe_key : String
        activity.dedupe_key
      end
    end

    # :nodoc: Shared by the copies of one attempt's context.
    class Numbers
      @last = Atomic(Int32).new(0)

      def next : Int32
        @last.add(1) + 1
      end
    end

    # The context of the step running in this fiber, or nil outside a step.
    def self.current? : Context?
      Fiber.current.azu_run_context
    end

    # The context of the step running in this fiber; raises outside a step.
    def self.current : Context
      current? || raise "Azu::Runs.current is only set while a run's step runs"
    end

    # The activity handler `handler`, run inside the step's context: `Runs.current` is set, the step runs in an
    # `Azu::RequestContext` with the run's request id, `JobStore` records it (queue `runs`, class `<run>/<step>`),
    # and `config.actor_check` may refuse it first.
    def self.wrap(handler : JoobQPro::Workflows::Activities::Handler) : JoobQPro::Workflows::Activities::Handler
      JoobQPro::Workflows::Activities::Handler.new do |input, activity|
        state = Runs.store.load(activity.workflow_id).try(&.first)
        actor = state.try { |found| Actor.from(found.search_attributes) }
        context = Context.new(activity.workflow_id, activity.step_id, activity.attempt, actor, activity)
        Runs.perform(state.try(&.name) || "run", context) { handler.call(input, activity) }
      end
    end

    # :nodoc:
    def self.perform(run : String, context : Context, &) : JSON::Any
      job = "#{context.run_id}:#{context.step}:#{context.attempt}"
      label = "#{run}/#{context.step}"
      JobStore.instance.record(job, QUEUE, "running", label, context.request_id)
      started = Time.instant
      previous = Fiber.current.azu_run_context
      Fiber.current.azu_run_context = context
      begin
        if (check = config.actor_check) && (actor = context.actor) && !check.call(actor)
          raise JoobQPro::Workflows::NonRetryableError.new("#{actor.id} may no longer act: the run stops")
        end
        output = RequestContext.with(context.request_id, method: "RUN", path: run, endpoint: label) { yield }
        JobStore.instance.record(job, QUEUE, "completed", duration_ms: (Time.instant - started).total_milliseconds)
        output
      rescue ex
        JobStore.instance.record(job, QUEUE, "failed", duration_ms: (Time.instant - started).total_milliseconds,
          error: "#{ex.class.name}: #{ex.message}"[0, 500])
        raise ex
      ensure
        Fiber.current.azu_run_context = previous
      end
    end

    # The queue name runs' steps are recorded under in `JobStore`.
    QUEUE = "runs"
  end
end

class Fiber
  # :nodoc:
  property azu_run_context : Azu::Runs::Context? = nil
end
