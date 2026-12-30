# Opt-in bridge between JoobQ background jobs and Azu.
#
#   # src/initializers/jobs.cr
#   require "azu/joobq"
#
#   JoobQ.configure do
#     queue "mail", 4, WelcomeMailJob
#   end
#   Azu::Jobs.install                      # after JoobQ is configured
#
# Requiring JoobQ sets up `Log` from the environment (`Log.setup_from_env`): require this file before the
# application configures its own logging, not after.
#
# What it gives:
#
# * a job that includes `Azu::Jobs::Traced` carries the id of the request that enqueued it, and runs under
#   that id: its log lines and SQL are tagged like the request's;
# * `Azu::Jobs.enqueue_later(job)` holds a job until the response is a success (`Azu::Jobs::Handler`);
# * the jobs a process enqueued and ran are kept in `Azu::JobStore`, which the development exception page
#   ("Jobs" panel) and `azu dev` read.
#
# The module is `Azu::Jobs`, not `Azu::JoobQ`: inside an app that includes `Azu`, `JoobQ` must keep meaning the shard.
require "joobq"
require "../job_store"
require "../request_context"
require "./traced"
require "./middleware"
require "./events"
require "./handler"
require "./catalog"

{% unless ::JoobQ.has_constant?("Middleware") && ::JoobQ.has_constant?("EventSink") && ::JoobQ.class.has_method?("enqueue") %}
  {% raise "azu/joobq needs JoobQ 0.8 or newer (JoobQ::Middleware, JoobQ::EventSink and JoobQ.enqueue(job)). Update the joobq shard." %}
{% end %}

module Azu
  module Jobs
    Log = ::Log.for("azu.jobs")

    @@sink : Events? = nil
    @@install_lock = Mutex.new

    # Adds `Middleware` to JoobQ's pipeline and subscribes `Events` to JoobQ's event bus. Call it after
    # `JoobQ.configure` (a new JoobQ configuration has a new pipeline) and before `JoobQ.forge`; calling it
    # again changes nothing.
    def self.install(store : JobStore = JobStore.instance) : Nil
      @@install_lock.synchronize do
        middlewares = ::JoobQ.config.middlewares
        middlewares << Middleware.new(store) unless middlewares.any?(Middleware)
        next if @@sink.try(&.store.same?(store))

        @@sink.try { |old| ::JoobQ::Events.unsubscribe(old) }
        sink = @@sink = Events.new(store)
        ::JoobQ::Events.subscribe(sink)
      end
    end

    # Whether `install` has put the middleware into the JoobQ configuration in effect.
    def self.installed? : Bool
      ::JoobQ.config.middlewares.any?(Middleware)
    end

    # :nodoc:
    #
    # Removes what `install` added (specs).
    def self.uninstall : Nil
      @@install_lock.synchronize do
        ::JoobQ.config.middlewares.reject!(Middleware)
        @@sink.try { |sink| ::JoobQ::Events.unsubscribe(sink) }
        @@sink = nil
      end
    end

    # Enqueues *job* once the request being served has answered with a success (a status below 400), and drops
    # it when the request fails or raises. A job for a record the request did not manage to save is then never
    # enqueued, and with `Handler` mounted outside `Azu::CQL::Middleware` the job is enqueued after the commit.
    #
    # Returns true when the job was held, false when it was enqueued at once: outside a request, or when
    # `Azu::Jobs::Handler` is not in the handler chain.
    #
    # With *in* the job runs that much later, counted from the call. A job expires some days after it is built
    # (`JoobQ.config.expires`); the delay is added to that, so a job never expires while it waits.
    def self.enqueue_later(job : ::JoobQ::Job, *, in delay : Time::Span? = nil) : Bool
      raise ArgumentError.new("in: must not be negative, got #{delay}") if delay.try(&.negative?)
      due = nil
      if delay && delay.positive?
        # Here, where the job is a local: a job can be a struct, and one read back from `HeldJob` is a copy.
        job.expires += delay.total_milliseconds.to_i64
        job.scheduled!
        due = Time.utc + delay
      end

      work = HeldJob.new(job, due)
      if held = Fiber.current.azu_held_jobs
        held << work
        true
      else
        work.enqueue
        false
      end
    end

    # :nodoc:
    #
    # A job and when it may run (nil: at once).
    record HeldJob, job : ::JoobQ::Job, due : Time? do
      def enqueue : Nil
        if time = due
          ::JoobQ.store.schedule(job, time.to_unix_ms)
          Jobs.note_enqueued(job)
        else
          ::JoobQ.enqueue(job)
        end
      end
    end

    # :nodoc:
    def self.note_enqueued(job : ::JoobQ::Job, store : JobStore = JobStore.instance) : Nil
      store.note_enqueued(job.jid.to_s, job.queue, job.class.name, request_id_of(job) || RequestContext.current_id)
    rescue ex
      Log.debug { "job not recorded: #{ex.message}" } # telemetry never fails an enqueue
    end

    # :nodoc:
    #
    # The request id a `Traced` job carries.
    def self.request_id_of(job : ::JoobQ::Job) : String?
      job.request_id.as?(String) if job.responds_to?(:request_id)
    end
  end
end

module JoobQ
  # Every `SomeJob.enqueue(...)` and `JoobQ.enqueue(job)` ends here: the bridge notes which request enqueued the job.
  def self.enqueue(job : Job) : String
    jid = previous_def
    ::Azu::Jobs.note_enqueued(job)
    jid
  end
end
