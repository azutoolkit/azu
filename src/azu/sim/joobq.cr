require "./sim"
require "../joobq/joobq"

module Azu
  module Sim
    # Background jobs inside a universe: `require "azu/sim/joobq"` and JoobQ enqueues into memory, with the
    # simulator as the worker. Each job is a task of the universe: it starts a little later than it was
    # enqueued, runs through the app's JoobQ middlewares (`Azu::Jobs::Middleware` included, so a traced job
    # keeps its request id), is retried with JoobQ's backoff on virtual time, and ends completed or dead.
    #
    # ```
    # Azu::Sim.eventually("every job ends", within: 1.hour) { Azu::Sim::Jobs.settled? }
    # Azu::Sim.invariant("no job dies") { Azu::Sim::Jobs.dead.empty? }
    # ```
    #
    # The `job-crash` fault kills the worker before a job or after it ran but before it was acknowledged, so
    # the job runs again (at-least-once delivery); `duplicate` delivers a job twice.
    #
    # JoobQ's own Throttle, Retry and Timeout middlewares talk to Redis and are left out; retries follow the
    # job's `retries` here. Queues must be registered (`JoobQ.configure { queue ... }`) as in the app.
    module Jobs
      # A job the simulator has seen, in its latest state.
      record Entry, jid : String, queue : String, state : String, attempts : Int32, error : String?

      # How long a crashed worker's job stays invisible before another worker takes it.
      class_property visibility_timeout : ::Time::Span = 30.seconds

      @@entries = {} of String => Entry
      @@order = [] of String

      def self.entries : Array(Entry)
        @@order.map { |jid| @@entries[jid] }
      end

      def self.in_state(state : String) : Array(Entry)
        entries.select { |entry| entry.state == state }
      end

      def self.completed : Array(Entry)
        in_state("completed")
      end

      def self.dead : Array(Entry)
        in_state("dead")
      end

      # Jobs that are neither completed nor dead: enqueued, scheduled, running or waiting for a retry.
      def self.pending : Array(Entry)
        entries.reject { |entry| entry.state == "completed" || entry.state == "dead" }
      end

      # Whether every job has reached a terminal state.
      def self.settled? : Bool
        pending.empty?
      end

      # :nodoc:
      def self.reset : Nil
        @@entries.clear
        @@order.clear
        ::JoobQ.config.store = Store.instance unless ::JoobQ.config.store.is_a?(Store)
      end

      # :nodoc:
      def self.track(jid : String, queue : String, state : String, attempts : Int32 = 0, error : String? = nil) : Nil
        @@order << jid unless @@entries.has_key?(jid)
        previous = @@entries[jid]?
        # A second delivery of a job that already completed does not make it pending again
        return if previous && previous.state == "completed" && state != "completed" && state != "dead"
        @@entries[jid] = Entry.new(jid, queue, state, {attempts, previous.try(&.attempts) || 0}.max, error)
      end

      # :nodoc:
      #
      # Hands a serialized job to the simulated worker, *delay* from now.
      def self.deliver(queue_name : String, json : String, jid : String, delay : ::Time::Span? = nil, attempt : Int32 = 1) : Nil
        return unless world = Sim.world?
        spawn(name: "job #{queue_name} #{jid[0, 8]}") do
          sleep(delay || world.latency)
          run(world, queue_name, json, jid, attempt)
        end
      end

      private def self.run(world : World, queue_name : String, json : String, jid : String, attempt : Int32) : Nil
        queue = ::JoobQ.queues[queue_name]?
        unless queue
          world.event("job.dead", "#{jid} no queue named #{queue_name} is registered")
          track(jid, queue_name, "dead", attempt, "no queue named #{queue_name}")
          return
        end
        if world.inject?("job-crash", "worker died before running #{jid}")
          return deliver(queue_name, json, jid, visibility_timeout, attempt)
        end
        deliver(queue_name, json, jid, world.latency, attempt) if world.inject?("duplicate", "job delivered twice: #{jid}")

        job = queue.parse_job(json)
        started = world.event("job.started", "#{jid} #{queue.job_type} attempt #{attempt}")
        track(jid, queue_name, "running", attempt)
        begin
          pipeline.call(job, queue, "sim-worker") { queue.perform(job) }
        rescue ex : Halt
          raise ex
        rescue ex
          return failed(world, queue_name, job, jid, attempt, ex, started)
        end
        if world.inject?("job-crash", "worker died after running #{jid}, before acknowledging it")
          return deliver(queue_name, json, jid, visibility_timeout, attempt)
        end
        world.event("job.completed", jid, cause: started)
        track(jid, queue_name, "completed", attempt)
      end

      private def self.failed(world : World, queue_name : String, job : ::JoobQ::Job, jid : String, attempt : Int32, ex : Exception, started : Int32) : Nil
        reason = "#{ex.class}: #{ex.message}"
        if job.retries > 0 && !ex.is_a?(::JoobQ::NonRetryableError)
          job.retries -= 1
          wait = ::JoobQ::ExponentialBackoff.delay_ms(attempt, world.random).milliseconds
          world.event("job.retrying", "#{jid} in #{wait} after #{reason}", cause: started)
          track(jid, queue_name, "retrying", attempt, reason)
          deliver(queue_name, job.to_json, jid, wait, attempt + 1)
        else
          world.event("job.dead", "#{jid} #{reason}", cause: started)
          track(jid, queue_name, "dead", attempt, reason)
        end
      end

      # The app's middlewares without the three of JoobQ that need Redis.
      private def self.pipeline : ::JoobQ::MiddlewarePipeline
        own = ::JoobQ.config.middlewares.reject do |middleware|
          middleware.is_a?(::JoobQ::Middleware::Throttle) || middleware.is_a?(::JoobQ::Middleware::Retry) || middleware.is_a?(::JoobQ::Middleware::Timeout)
        end
        ::JoobQ::MiddlewarePipeline.new(own)
      end

      # The store JoobQ enqueues into while the simulator is the worker. It keeps nothing but what `Jobs`
      # tracks: a job handed to it is on its way to a simulated worker.
      class Store < ::JoobQ::Store
        class_getter instance : Store { new }

        def enqueue(job : ::JoobQ::Job) : String
          jid = job.jid.to_s
          Sim.world?.try(&.event("job.enqueued", "#{jid} #{job.class} on #{job.queue}"))
          Jobs.track(jid, job.queue, "enqueued")
          Jobs.deliver(job.queue, job.to_json, jid)
          jid
        end

        def enqueue_batch(jobs : Array(::JoobQ::Job), batch_size : Int32 = 1000) : Nil
          jobs.each { |job| enqueue(job) }
        end

        # *delay_in_ms* is when the job is due, in Unix milliseconds (JoobQ's convention).
        def schedule(job : ::JoobQ::Job, delay_in_ms : Int64, delay_set : String = "scheduled") : Nil
          jid = job.jid.to_s
          wait = {(delay_in_ms - ::Time.utc.to_unix_ms).milliseconds, ::Time::Span.zero}.max
          Sim.world?.try(&.event("job.scheduled", "#{jid} #{job.class} on #{job.queue} in #{wait}"))
          Jobs.track(jid, job.queue, "scheduled")
          Jobs.deliver(job.queue, job.to_json, jid, wait)
        end

        def schedule_job(job : String, schedule_time : Int64) : Nil
          parsed = JSON.parse(job)
          jid = parsed["jid"].as_s
          queue = parsed["queue"].as_s
          Jobs.track(jid, queue, "scheduled")
          Jobs.deliver(queue, job, jid, {(schedule_time - ::Time.utc.to_unix_ms).milliseconds, ::Time::Span.zero}.max)
        end

        def mark_as_dead(job : ::JoobQ::Job, expiration_time : Int64) : Nil
          Jobs.track(job.jid.to_s, job.queue, "dead")
        end

        def queue_size(queue_name : String) : Int64
          Jobs.pending.count { |entry| entry.queue == queue_name }.to_i64
        end

        def processing_queue_size(queue_name : String) : Int64
          Jobs.in_state("running").count { |entry| entry.queue == queue_name }.to_i64
        end

        # Nothing below has a meaning here: the simulator hands jobs to its worker itself.

        def clear_queue(queue_name : String) : Nil
        end

        def delete_job(job : String) : Nil
        end

        def dequeue(queue_name : String, klass : Class) : String?
        end

        def claim_job(queue_name : String, worker_id : String, klass : Class) : String?
        end

        def claim_jobs_batch(queue_name : String, worker_id : String, klass : Class, batch_size : Int32) : Array(String)
          [] of String
        end

        def release_job_claim(queue_name : String, worker_id : String) : Nil
        end

        def release_job_claims_batch(queue_name : String, worker_id : String, job_count : Int32) : Nil
        end

        def move_job_back_to_queue(queue_name : String, include_self : Bool = false) : Bool
          false
        end

        def fetch_due_jobs(current_time : ::Time, delay_set : String, limit : Int32, remove : Bool) : Array(String)
          [] of String
        end

        def list_jobs(queue_name : String, page_number : Int32 = 1, page_size : Int32 = 200) : Array(String)
          [] of String
        end

        def cleanup_job(job_json : String, queue_name : String) : Bool
          true
        end

        def mark_job_completed(job_json : String, queue_name : String) : Bool
          true
        end

        def verify_job_removed_from_processing?(job_id : String, queue_name : String) : Bool
          true
        end

        def cleanup_jobs_batch(job_jsons : Array(String), queue_name : String) : Nil
        end
      end
    end

    on_universe_start { Jobs.reset }
    self.job_replayer = ->(queue : String, payload : String) { ::JoobQ.enqueue(queue, payload); nil }
  end
end

module JoobQ
  class DelayedJobScheduler
    # `Job.delay(for:)` builds a scheduler on the Redis store whatever the configuration says.
    def delay(job : Job, delay_time : Time::Span)
      if Azu::Sim.world?
        Azu::Sim::Jobs::Store.instance.schedule(job, delay_time.from_now.to_unix_ms)
      else
        previous_def
      end
    end
  end
end
