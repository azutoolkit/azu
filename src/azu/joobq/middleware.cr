module Azu
  module Jobs
    # Runs every job inside an `Azu::RequestContext`, so what the job does (SQL through `azu/cql`, log lines that
    # read `RequestContext.current_id`) is tagged, and records the run in `JobStore`.
    #
    # The id is the `request_id` of a `Traced` job, else `job_<jid>`. In the context the method is `JOB`, the path
    # is the queue name and the endpoint is the job class. `Azu::Jobs.install` adds it last, which makes it the
    # innermost middleware: a failure is recorded here and then reaches JoobQ's retry.
    class Middleware
      include ::JoobQ::Middleware

      def initialize(@store : JobStore = JobStore.instance)
      end

      def matches?(job : ::JoobQ::Job, queue : ::JoobQ::BaseQueue) : Bool
        true
      end

      def call(job : ::JoobQ::Job, queue : ::JoobQ::BaseQueue, worker_id : String, next_middleware : ->) : Nil
        jid = job.jid.to_s
        request_id = Jobs.request_id_of(job)
        started = Time.instant
        @store.record(jid, queue.name, "running", job.class.name, request_id)

        begin
          RequestContext.with(request_id || "job_#{jid}", method: "JOB", path: queue.name, endpoint: job.class.name) do
            next_middleware.call
          end
        rescue ex
          @store.record(jid, queue.name, "failed", duration_ms: elapsed_ms(started), error: "#{ex.class.name}: #{ex.message}"[0, 500])
          raise ex
        end
        @store.record(jid, queue.name, "completed", duration_ms: elapsed_ms(started))
      end

      private def elapsed_ms(started : Time::Instant) : Float64
        (Time.instant - started).total_milliseconds
      end
    end
  end
end
