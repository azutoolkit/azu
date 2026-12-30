require "../../spec_helper"
require "../../support/integration_helpers"
require "../../../src/azu/joobq"
require "../../../src/azu/dev/dev"

include IntegrationHelpers

private QUEUE = "azu_spec_bridge"

struct AzuSpecTracedJob
  include JoobQ::Job
  include Azu::Jobs::Traced

  class_property seen = [] of String?

  getter note : String

  def initialize(@note : String = "n")
    @queue = "azu_spec_bridge"
    @retries = 0
    @max_retries = 0
  end

  def perform
    self.class.seen << Azu::RequestContext.current_id
  end
end

struct AzuSpecPlainJob
  include JoobQ::Job

  getter? fail : Bool

  def initialize(@fail : Bool = false)
    @queue = "azu_spec_bridge"
    @retries = 0
    @max_retries = 0
  end

  def perform
    raise ArgumentError.new("no good") if fail?
  end
end

struct AzuSpecSecretJob
  include JoobQ::Job

  encrypted_property card : String

  def initialize(@card : String)
    @queue = "azu_spec_bridge"
  end

  def perform
    raise "charge failed for #{card}"
  end
end

# The last handler of a chain: answers with a status and holds a job on the way.
private class HoldAndAnswer
  include HTTP::Handler

  def initialize(@status : Int32, @raise : Bool = false, @delay : Time::Span? = nil)
  end

  def call(context : HTTP::Server::Context)
    Azu::Jobs.enqueue_later(AzuSpecPlainJob.new, in: @delay).should be_true
    raise "endpoint failed" if @raise
    context.response.status_code = @status
  end
end

private def serve(status : Int32, raise_error : Bool = false, delay : Time::Span? = nil) : Nil
  handler = Azu::Jobs::Handler.new
  handler.next = HoldAndAnswer.new(status, raise_error, delay)
  context, _io = create_context("POST", "/orders")
  handler.call(context)
end

private def queued : Int64
  JoobQ.store.queue_size(QUEUE)
end

private def delayed : Array(String)
  redis = JoobQ.store.as(JoobQ::RedisStore).redis
  redis.zrangebyscore(JoobQ::RedisStore::DELAYED_SET, "-inf", "+inf").map(&.to_s).select(&.includes?(QUEUE))
end

private def spec_queue
  JoobQ::Queue(AzuSpecPlainJob).new(QUEUE, 1)
end

describe "azu/joobq" do
  Spec.before_suite do
    JoobQ.set_config(JoobQ::Configure.new)
  end

  before_each do
    JoobQ.store.clear_queue(QUEUE)
    Azu::JobStore.instance.clear
    AzuSpecTracedJob.seen.clear
  end

  # Right after these examples, not at the end of the suite: by then other specs have cut every client's connection
  # to Redis on purpose, and JoobQ reports a command on a cut connection instead of retrying it.
  after_all do
    JoobQ.store.clear_queue(QUEUE)
  end

  describe Azu::Jobs::Traced do
    it "gives a job built during a request that request's id, and keeps it through the stored form" do
      job = Azu::RequestContext.with("req-trace") { AzuSpecTracedJob.new("a") }
      job.request_id.should eq "req-trace"

      stored = AzuSpecTracedJob.from_json(job.to_json)
      stored.request_id.should eq "req-trace"
      stored.jid.should eq job.jid
    end

    it "is nil for a job built outside a request, and reads a stored job that has no request id" do
      job = AzuSpecTracedJob.new
      job.request_id.should be_nil

      without = JSON.parse(job.to_json).as_h.reject("request_id").to_json
      AzuSpecTracedJob.from_json(without).request_id.should be_nil
    end
  end

  describe Azu::Jobs::Traced do
    it "does not take the id of a request that only reads a stored job" do
      stored = AzuSpecTracedJob.new.to_json

      read = Azu::RequestContext.with("req-reader") { AzuSpecTracedJob.from_json(stored) }
      read.request_id.should be_nil
    end
  end

  describe Azu::Jobs::Middleware do
    it "keeps the values of encrypted properties out of the recorded error" do
      store = Azu::JobStore.new
      job = AzuSpecSecretJob.new("4111-SECRET-CARD")

      expect_raises(Exception, "4111-SECRET-CARD") do
        Azu::Jobs::Middleware.new(store).call(job, spec_queue, "w1", -> { job.perform })
      end

      error = store.jobs.first.error.should_not be_nil
      error.should_not contain "4111"
      error.should start_with "Exception: charge failed for"
    end

    it "runs a traced job under the id of the request that enqueued it" do
      store = Azu::JobStore.new
      job = Azu::RequestContext.with("req-run") { AzuSpecTracedJob.new }
      inside = nil

      Azu::Jobs::Middleware.new(store).call(job, spec_queue, "w1", -> {
        inside = Azu::RequestContext.current?
        job.perform
      })

      info = inside.should_not be_nil
      info.request_id.should eq "req-run"
      info.method.should eq "JOB"
      info.path.should eq QUEUE
      info.endpoint.should eq "AzuSpecTracedJob"
      AzuSpecTracedJob.seen.should eq ["req-run"]
      Azu::RequestContext.current?.should be_nil

      recorded = store.jobs.first
      recorded.state.should eq "completed"
      recorded.request_id.should eq "req-run"
      recorded.duration_ms.should_not be_nil
    end

    it "names an untraced job's context after the job id" do
      job = AzuSpecPlainJob.new
      id = nil
      Azu::Jobs::Middleware.new(Azu::JobStore.new).call(job, spec_queue, "w1", -> { id = Azu::RequestContext.current_id; nil })
      id.should eq "job_#{job.jid}"
    end

    it "records a failure and lets it reach JoobQ's retry" do
      store = Azu::JobStore.new
      job = AzuSpecPlainJob.new(fail: true)

      expect_raises(ArgumentError, "no good") do
        Azu::Jobs::Middleware.new(store).call(job, spec_queue, "w1", -> { job.perform })
      end

      recorded = store.jobs.first
      recorded.state.should eq "failed"
      recorded.error.should eq "ArgumentError: no good"
      Azu::RequestContext.current?.should be_nil
    end
  end

  describe "Azu::Jobs.install" do
    it "adds the middleware last and only once" do
      Azu::Jobs.uninstall
      Azu::Jobs.installed?.should be_false
      Azu::Jobs.install
      Azu::Jobs.install

      JoobQ.config.middlewares.count(&.is_a?(Azu::Jobs::Middleware)).should eq 1
      JoobQ.config.middlewares.last.should be_a(Azu::Jobs::Middleware)
      Azu::Jobs.installed?.should be_true
    ensure
      Azu::Jobs.uninstall
    end
  end

  describe "JoobQ.enqueue" do
    it "records which request enqueued a job, traced or not" do
      Azu::RequestContext.with("req-enqueue") do
        AzuSpecPlainJob.enqueue
        AzuSpecTracedJob.enqueue(note: "b")
      end
      JoobQ.enqueue(AzuSpecPlainJob.new)

      queued.should eq 3
      jobs = Azu::JobStore.instance.jobs
      jobs.map(&.state).uniq!.should eq ["enqueued"]
      jobs.map(&.job_class).should eq %w[AzuSpecPlainJob AzuSpecTracedJob AzuSpecPlainJob]
      jobs.map(&.request_id).should eq ["req-enqueue", "req-enqueue", nil]
      Azu::JobStore.instance.for_request("req-enqueue").size.should eq 2
    end
  end

  describe "Azu::Jobs.enqueue_later" do
    it "enqueues the held jobs when the response is a success" do
      serve(201)
      queued.should eq 1
    end

    it "drops them when the response is an error" do
      serve(422)
      serve(500)
      queued.should eq 0
      Azu::JobStore.instance.size.should eq 0
    end

    it "drops them when the request raises" do
      expect_raises(Exception, "endpoint failed") { serve(200, raise_error: true) }
      queued.should eq 0
      Fiber.current.azu_held_jobs.should be_nil
    end

    it "schedules a held job with a delay on success only" do
      serve(500, delay: 1.hour)
      delayed.size.should eq 0
      serve(201, delay: 1.hour)
      queued.should eq 0
      delayed.size.should eq 1
    ensure
      delayed.each { |job| JoobQ.store.as(JoobQ::RedisStore).redis.zrem(JoobQ::RedisStore::DELAYED_SET, job) }
    end

    it "enqueues at once outside a request" do
      Azu::Jobs.enqueue_later(AzuSpecPlainJob.new).should be_false
      queued.should eq 1
    end
  end

  describe Azu::Jobs::Events do
    it "records retries, dead jobs and jobs it has not seen enqueued, and never moves a known job back" do
      store = Azu::JobStore.new
      sink = Azu::Jobs::Events.new(store)
      event = ->(type : String, jid : String) { JoobQ::Event.new(type, JSON.parse({jid: jid, queue: QUEUE}.to_json)) }

      store.record("j1", QUEUE, "completed", "AzuSpecPlainJob")
      sink.publish_all([event.call("job.enqueued", "j1"), event.call("job.started", "j1"), event.call("job.completed", "j1"),
                        event.call("job.enqueued", "j2"), event.call("job.retrying", "j3"), event.call("job.dead", "j3"),
                        JoobQ::Event.new("queue.paused", JSON.parse(%({"queue":"x"})))])

      store.jobs.map { |job| {job.id, job.state} }.should eq [{"j1", "completed"}, {"j2", "enqueued"}, {"j3", "dead"}]
    end
  end

  describe "Azu::Dev::Telemetry" do
    it "has a jobs field only when jobs were recorded" do
      config = Azu::Configuration.new
      JSON.parse(Azu::Dev::Telemetry.snapshot(config).to_json)["jobs"].raw.should be_nil

      Azu::RequestContext.with("req-telemetry") { AzuSpecPlainJob.enqueue }
      jobs = JSON.parse(Azu::Dev::Telemetry.snapshot(config).to_json)["jobs"]
      jobs["counts"]["enqueued"].as_i.should eq 1
      jobs["recent"][0]["job"].as_s.should eq "AzuSpecPlainJob"
      jobs["recent"][0]["request_id"].as_s.should eq "req-telemetry"
    end
  end
end
