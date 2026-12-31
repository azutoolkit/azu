require "json"
require "./clock"
require "./redaction"

module Azu
  # One background job as the process saw it: where it was enqueued, by which request, and how it ended.
  struct JobMetric
    include JSON::Serializable

    STATES = %w[enqueued running completed failed retrying dead]

    getter id : String
    getter queue : String
    getter state : String
    getter job_class : String?
    # The request that enqueued the job (or, in a worker, the request id the job carried).
    getter request_id : String?
    getter duration_ms : Float64?
    getter error : String?
    getter updated_ms : Int64

    def initialize(@id, @queue, @state, @job_class = nil, @request_id = nil, @duration_ms = nil, @error = nil,
                   @updated_ms = Clock.now.to_unix_ms)
    end

    def failed? : Bool
      @state == "failed" || @state == "dead"
    end
  end

  # The most recent background jobs this process enqueued or ran, for the development exception page and
  # `azu dev`. It knows no job library: a bridge (such as `azu/joobq`) records into it. Bounded: the oldest
  # job leaves when a new one arrives at capacity.
  class JobStore
    MAX_JOBS = 500

    class_getter instance : JobStore = JobStore.new

    getter capacity : Int32
    # Set by `Dev::Observation` outside development: an error is kept without the values in it.
    property? redact : Bool = false

    def initialize(@capacity : Int32 = MAX_JOBS)
      raise ArgumentError.new("capacity must be positive, got #{@capacity}") unless @capacity > 0
      @jobs = {} of String => JobMetric
      @mutex = Mutex.new
    end

    # Records a job's new state. What an earlier record knew and this call does not say (class, request id) is
    # kept. The error and the duration belong to one attempt: `running` forgets both, `completed` forgets the error.
    def record(id : String, queue : String, state : String, job_class : String? = nil, request_id : String? = nil,
               duration_ms : Float64? = nil, error : String? = nil) : Nil
      error = error.try { |message| Redaction.text(message) } if redact?
      job = @mutex.synchronize do
        known = @jobs.delete(id) # re-inserted below, so the job updated longest ago is the one evicted
        unless state == "running"
          duration_ms ||= known.try(&.duration_ms)
          error ||= known.try(&.error) unless state == "completed"
        end
        put JobMetric.new(id, queue, state, job_class || known.try(&.job_class), request_id || known.try(&.request_id),
          duration_ms, error)
      end
      Instrumentation.report_job(job)
    end

    # Records who enqueued a job. A job that is already known (a worker of this process can run it before the
    # enqueuing fiber gets here) keeps its state and gains the class and the request id.
    def note_enqueued(id : String, queue : String, job_class : String?, request_id : String?) : Nil
      @mutex.synchronize do
        known = @jobs.delete(id)
        put JobMetric.new(id, queue, known.try(&.state) || "enqueued", job_class || known.try(&.job_class),
          request_id || known.try(&.request_id), known.try(&.duration_ms), known.try(&.error))
      end
    end

    # Records the job only when nothing is known about it yet.
    def record_new(id : String, queue : String, state : String) : Nil
      @mutex.synchronize do
        put JobMetric.new(id, queue, state) unless @jobs.has_key?(id)
      end
    end

    private def put(job : JobMetric) : JobMetric
      @jobs[job.id] = job
      @jobs.shift if @jobs.size > @capacity
      job
    end

    def known?(id : String) : Bool
      @mutex.synchronize { @jobs.has_key?(id) }
    end

    # The last *limit* jobs, oldest first.
    def jobs(limit : Int32 = @capacity) : Array(JobMetric)
      @mutex.synchronize { @jobs.values.last(limit) }
    end

    def for_request(request_id : String) : Array(JobMetric)
      @mutex.synchronize { @jobs.values.select { |job| job.request_id == request_id } }
    end

    # How many of the kept jobs are in each state.
    def counts : Hash(String, Int32)
      @mutex.synchronize { @jobs.values.tally_by(&.state) }
    end

    def size : Int32
      @mutex.synchronize { @jobs.size }
    end

    def clear : Nil
      @mutex.synchronize { @jobs.clear }
    end
  end
end
