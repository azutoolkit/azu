module Azu
  module Jobs
    # A `JoobQ::EventSink` that keeps `JobStore` up to date with what JoobQ decides after a run: a retry is
    # scheduled, a job is dead. It also learns of jobs enqueued in ways `JoobQ.enqueue` does not see (a batch).
    # Runs and their outcome are recorded by `Middleware`, in the fiber that ran the job; JoobQ delivers events
    # later, from its own fiber, so an event never moves a job back to an earlier state.
    class Events
      include ::JoobQ::EventSink

      STATES = {"job.retrying" => "retrying", "job.dead" => "dead"}

      getter store : JobStore

      def initialize(@store : JobStore = JobStore.instance)
      end

      def publish(event : ::JoobQ::Event) : Nil
        jid = event.data["jid"]?.try(&.as_s?)
        queue = event.data["queue"]?.try(&.as_s?)
        return unless jid && queue

        if state = STATES[event.type]?
          @store.record(jid, queue, state)
        elsif event.type == "job.enqueued"
          @store.record_new(jid, queue, "enqueued")
        end
      end
    end
  end
end
