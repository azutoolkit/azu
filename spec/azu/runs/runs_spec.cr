require "../../spec_helper"
require "../../../src/azu/runs/runs"
require "../../../src/azu/ai/testing"
require "../../../src/azu/ai/assistant"

# Runs in a namespace of their own, so nothing else on the spec Redis is touched or seen, over a Redis pool of their
# own: other specs kill the connections of JoobQ's shared pool (pub_sub_spec kills every client that last published).
private NAMESPACE = "azuspec#{Random.rand(1_000_000)}"
private TRANSPORT = JoobQ::RedisStore.new(pool_size: 20)

struct AzuSpecRunNumber
  include JSON::Serializable
  getter n : Int32

  def initialize(@n : Int32)
  end
end

class AzuSpecRunDouble
  def perform(input : AzuSpecRunNumber, context : JoobQPro::Workflows::ActivityContext) : Int32
    input.n * 2
  end
end

# Who the step runs for, and with which request id.
class AzuSpecRunWhoami
  def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : Array(String?)
    run = Azu::Runs.current
    [run.actor.try(&.id), run.actor.try(&.delegator), Azu::RequestContext.current_id]
  end
end

class AzuSpecRunFlaky
  class_property calls = 0

  def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : Int32
    self.class.calls += 1
    raise "not yet" if self.class.calls < 2
    self.class.calls
  end
end

class AzuSpecRunBroken
  def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : Int32
    raise JoobQPro::Workflows::NonRetryableError.new("the input is wrong")
  end
end

Azu::Runs.define "spec-deploy", timeout: 1.minute do
  step :double, AzuSpecRunDouble
  approval :ship, timeout: 2.seconds
  step :release, AzuSpecRunWhoami
end

Azu::Runs.define "spec-flaky", timeout: 1.minute do
  step :flaky, AzuSpecRunFlaky, retry: retry_policy(attempts: 3, initial: 10.milliseconds)
end

# Asks a fake model, then fails once after the answer came back: the retry must not ask again.
class AzuSpecRunAsk
  class_property model_calls = 0
  class_property attempts = 0

  def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : String
    self.class.attempts += 1
    answer = Azu::LLM.call(model: "fake-1", prompt: "classify the ticket") do |call|
      self.class.model_calls += 1
      call.tokens(10, 2)
      "billing"
    end
    raise "the post after the call failed" if self.class.attempts == 1
    answer
  end
end

struct AzuSpecRunTriage
  include Azu::Request
  getter severity : Int32
  validate severity, gte: 1, lte: 4
end

# Asks for a typed answer, then fails once.
class AzuSpecRunTyped
  class_property attempts = 0

  def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : Int32
    self.class.attempts += 1
    severity = Azu::AI.ask(AzuSpecRunTriage, "My card is refused").severity
    raise "the post after the call failed" if self.class.attempts == 1
    severity
  end
end

# Streams an answer, then fails once.
class AzuSpecRunStream
  class_getter pieces = [] of Array(String)

  def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : String
    @@pieces << (now = [] of String)
    answer = Azu::AI.stream("Say it") { |text| now << text }
    raise "the post after the call failed" if @@pieces.size == 1
    answer.text
  end
end

# An assistant in a step that fails once after it is done: the retry repeats neither the model's calls nor the tool's.
struct AzuSpecRunTool
  include Azu::Endpoint(Azu::BareRequest, Azu::Response::Empty)
  class_property calls = 0
  mcp_tool "spec_run_tool"

  def call : Azu::Response::Empty
    self.class.calls += 1
    status 204
    Azu::Response::Empty.new
  end
end

class AzuSpecRunAssistant
  class_getter app : Azu::App { Azu::App.new.tap(&.router.post("/spec-run-tool", AzuSpecRunTool)) }
  class_property attempts = 0

  def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : String
    ada = Azu::Auth::Identity.new("ada")
    # The same question twice in one step: two calls of the tool, not one that is told twice.
    Azu::AI::Assistant.new(for: ada, tools: ["spec_run_tool"], app: AzuSpecRunAssistant.app).ask("Do it")
    turn = Azu::AI::Assistant.new(for: ada, tools: ["spec_run_tool"], app: AzuSpecRunAssistant.app).ask("Do it")
    raise "failed after the assistant" if (AzuSpecRunAssistant.attempts += 1) == 1
    turn.text
  end
end

Azu::Runs.define "spec-assistant", timeout: 1.minute do
  step :help, AzuSpecRunAssistant, retry: retry_policy(attempts: 3, initial: 10.milliseconds)
end

# A person's yes, carried out in a step that fails afterwards: the retry is the same decision, not a second one.
class AzuSpecRunDecision
  class_property saved = ""
  class_property question = ""
  class_property attempts = 0

  def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : String
    assistant = Azu::AI::Assistant.from_json(AzuSpecRunDecision.saved, for: Azu::Auth::Identity.new("ada"), app: AzuSpecRunAssistant.app)
    turn = assistant.decide(AzuSpecRunDecision.question, approve: true)
    raise "failed after the decision" if (AzuSpecRunDecision.attempts += 1) == 1
    turn.text
  end
end

Azu::Runs.define "spec-decision", timeout: 1.minute do
  step :decide, AzuSpecRunDecision, retry: retry_policy(attempts: 3, initial: 10.milliseconds)
end

Azu::Runs.define "spec-stream", timeout: 1.minute do
  step :say, AzuSpecRunStream, retry: retry_policy(attempts: 3, initial: 10.milliseconds)
end

Azu::Runs.define "spec-typed", timeout: 1.minute do
  step :triage, AzuSpecRunTyped, retry: retry_policy(attempts: 3, initial: 10.milliseconds)
end

Azu::Runs.define "spec-ask", timeout: 1.minute do
  step :ask, AzuSpecRunAsk, retry: retry_policy(attempts: 3, initial: 10.milliseconds)
end

Azu::Runs.define "spec-broken", timeout: 1.minute do
  step :broken, AzuSpecRunBroken, retry: retry_policy(attempts: 3, initial: 10.milliseconds)
end

Azu::Runs.define "spec-gated", timeout: 1.minute do
  approval :ship, by: Azu::Access.role("deployer"), timeout: 30.seconds
end

private def person(id : String, roles = [] of String) : Azu::Auth::Identity
  Azu::Auth::Identity.new(id, roles: roles)
end

private def agent(id : String, for delegator : Azu::Auth::Principal? = nil) : Azu::Auth::Agent
  Azu::Auth::Agent.new(id, delegator: delegator)
end

private def with_worker(&)
  worker = Azu::Runs.worker(activity_workers: 2, orchestrators: 1, scheduler: false, transport: TRANSPORT)
  worker.start
  begin
    yield worker
  ensure
    worker.stop
  end
end

# Waits until the run's step `step` is waiting for its signal.
private def waiting_on(id : String, step : String, principal : Azu::Auth::Principal) : Azu::Runs::Status
  deadline = Time.instant + 10.seconds
  loop do
    status = Azu::Runs.status(id, principal: principal).not_nil!
    return status if status.waiting.try(&.step) == step
    raise "#{id} never waited on #{step}: #{status.to_json}" if Time.instant > deadline || status.done?
    sleep 20.milliseconds
  end
end

describe Azu::Runs do
  before_each do
    Azu::Runs.store = JoobQPro::Workflows::Store.new(TRANSPORT.redis, namespace: NAMESPACE)
  end

  ada = person("ada")
  bob = person("bob")

  it "gives the catalog each run with its steps, and an approval as one step that a person decides" do
    entry = Azu::Instrumentation.catalog_sections["runs"].call(Azu::CONFIG).find!(&.name.==("spec-deploy"))
    entry.facts["steps"].should eq "double, ship (a person decides), release"
  end

  it "runs the steps for the principal that started it, and waits for a person's approval" do
    with_worker do
      helper = agent("agent-7", for: ada)
      id = Azu::Runs.start("spec-deploy", {n: 21}, principal: helper)
      status = waiting_on(id, "ship", ada)
      status.actor.not_nil!.id.should eq "agent-7"
      status.actor.not_nil!.agent?.should be_true
      status.steps.find! { |step| step.id == "double" }.state.should eq "completed"

      decision = Azu::Runs.approve(id, "ship", principal: bob, note: "looks fine")
      decision.by.should eq "bob"

      done = Azu::Runs.wait(id, principal: helper, timeout: 10.seconds)
      done.status.should eq "completed"
      output = Azu::Runs.output(id, principal: ada).not_nil!
      output["double"].should eq 42
      output["ship"]["by"].should eq "bob"
      output["release"][0].should eq "agent-7"
      output["release"][1].should eq "ada"
      output["release"][2].as_s.should_not be_empty
    end
  end

  it "replays a step's model answer on a retry instead of calling again" do
    events = [] of Azu::Instrumentation::LLMEvent
    listening = true
    Azu::Instrumentation.on_llm(-> { listening }) { |event| events << event }
    begin
      with_worker do
        id = Azu::Runs.start("spec-ask", nil, principal: ada)
        Azu::Runs.wait(id, principal: ada, timeout: 10.seconds).status.should eq "completed"
        Azu::Runs.output(id, principal: ada).not_nil!["ask"].should eq "billing"
        AzuSpecRunAsk.attempts.should eq 2
        AzuSpecRunAsk.model_calls.should eq 1
        events.map(&.outcome).should eq ["ok", "replayed"]
        events.map(&.run_id).uniq.should eq [id]
        events.last.tokens_in.should eq 10
        Azu::Runs.store.redis.ttl(Azu::Runs.memo_key(id)).should be > 0
      end
    ensure
      listening = false
    end
  end

  it "asks a model of azu/ai no second time when its step is retried, the correction included" do
    model = Azu::AI.fake { |request| request.messages.size == 1 ? %({"severity": 9}) : %({"severity": 2}) }
    with_worker do
      id = Azu::Runs.start("spec-typed", nil, principal: ada)
      Azu::Runs.wait(id, principal: ada, timeout: 10.seconds).status.should eq "completed"
      Azu::Runs.output(id, principal: ada).not_nil!["triage"].should eq 2
      AzuSpecRunTyped.attempts.should eq 2
      model.requests.size.should eq 2
    end
  ensure
    Azu::AI.unfake
  end

  it "gives a retried step its streamed answer in one piece, without asking again" do
    model = Azu::AI.fake { "One two" }
    with_worker do
      id = Azu::Runs.start("spec-stream", nil, principal: ada)
      Azu::Runs.wait(id, principal: ada, timeout: 10.seconds).status.should eq "completed"
      AzuSpecRunStream.pieces.should eq [["One ", "two"], ["One two"]]
      model.requests.size.should eq 1
    end
  ensure
    Azu::AI.unfake
  end

  it "repeats nothing an assistant did when its step is retried" do
    model = Azu::AI.fake { |request| request.messages.last.results.empty? ? Azu::AI.use("spec_run_tool") : "Done" }
    with_worker do
      id = Azu::Runs.start("spec-assistant", nil, principal: ada)
      Azu::Runs.wait(id, principal: ada, timeout: 10.seconds).status.should eq "completed"
      Azu::Runs.output(id, principal: ada).not_nil!["help"].should eq "Done"
      {AzuSpecRunAssistant.attempts, model.requests.size, AzuSpecRunTool.calls}.should eq({2, 4, 2})
    end
  ensure
    Azu::AI.unfake
  end

  it "takes the retry of a decision as the same decision" do
    AzuSpecRunTool.calls = 0
    Azu::AI.fake { |request| request.messages.last.results.empty? ? Azu::AI.use("spec_run_tool") : "Done" }
    assistant = Azu::AI::Assistant.new(for: ada, tools: ["spec_run_tool"], confirm: ["spec_run_tool"], app: AzuSpecRunAssistant.app)
    AzuSpecRunDecision.question = assistant.ask("Do it").question.not_nil!
    AzuSpecRunDecision.saved = assistant.to_json
    with_worker do
      id = Azu::Runs.start("spec-decision", nil, principal: ada)
      Azu::Runs.wait(id, principal: ada, timeout: 10.seconds).status.should eq "completed"
      {AzuSpecRunDecision.attempts, AzuSpecRunTool.calls}.should eq({2, 1})
    end
  ensure
    Azu::AI.unfake
  end

  it "asks again for a typed answer that was wrong twice when the step is retried" do
    AzuSpecRunTyped.attempts = 1 # past the failure of its own
    asked = 0
    Azu::AI.fake { (asked += 1) < 3 ? %({"severity": 9}) : %({"severity": 2}) }
    with_worker do
      id = Azu::Runs.start("spec-typed", nil, principal: ada)
      Azu::Runs.wait(id, principal: ada, timeout: 10.seconds).status.should eq "completed"
      Azu::Runs.output(id, principal: ada).not_nil!["triage"].should eq 2
      asked.should eq 3
    end
  ensure
    Azu::AI.unfake
  end

  it "memoizes by step and key, and only inside a step" do
    Azu::Runs.memo("outside") { 1 }.should eq 1
    Azu::Runs.memo("outside") { 2 }.should eq 2

    run = "memo-#{Random.rand(1_000_000)}"
    calls = 0
    answer = ->(step : String, attempt : Int32, key : String) do
      activity = JoobQPro::Workflows::ActivityContext.new(run, step, attempt, nil, store: Azu::Runs.store, namespace: NAMESPACE)
      context = Azu::Runs::Context.new(run, step, attempt, nil, activity)
      Azu::Runs.perform("memo", context) { JSON::Any.new(Azu::Runs.memo(key) { calls += 1; {n: calls} }.to_json) }
    end
    answer.call("a", 1, "k").should eq answer.call("a", 2, "k")
    calls.should eq 1
    answer.call("b", 1, "k")
    answer.call("a", 1, "other")
    calls.should eq 3
  end

  it "never lets an agent decide an approval" do
    with_worker do
      id = Azu::Runs.start("spec-deploy", {n: 1}, principal: ada)
      waiting_on(id, "ship", ada)
      expect_raises(Azu::Runs::Refused, /agent/) do
        Azu::Runs.approve(id, "ship", principal: agent("agent-7", for: ada))
      end
      Azu::Runs.cancel(id, principal: ada, reason: "not needed").should be_true
      cancelled = Azu::Runs.wait(id, principal: ada, timeout: 10.seconds)
      cancelled.status.should eq "cancelled"
    end
  end

  it "fails the run when the approval is declined, or not given in time" do
    with_worker do
      declined = Azu::Runs.start("spec-deploy", {n: 1}, principal: ada)
      waiting_on(declined, "ship", ada)
      Azu::Runs.approve(declined, "ship", principal: bob, approve: false, note: "not today")
      status = Azu::Runs.wait(declined, principal: ada, timeout: 10.seconds)
      status.status.should eq "failed"
      status.error.should eq "declined by bob: not today"

      quiet = Azu::Runs.start("spec-deploy", {n: 1}, principal: ada)
      status = Azu::Runs.wait(quiet, principal: ada, timeout: 15.seconds)
      status.status.should eq "failed"
      status.steps.find! { |step| step.id == "ship" }.state.should eq "failed"
    end
  end

  it "asks the approval step's requirement of the approver, and refuses a step that is not waiting" do
    with_worker do
      id = Azu::Runs.start("spec-gated", nil, principal: ada)
      waiting_on(id, "ship", ada)
      expect_raises(Azu::Runs::Refused, /may not decide/) { Azu::Runs.approve(id, "ship", principal: bob) }
      expect_raises(Azu::Runs::Refused, /no approval step/) { Azu::Runs.approve(id, "nope", principal: bob) }
      Azu::Runs.approve(id, "ship", principal: person("cy", ["deployer"]))
      Azu::Runs.wait(id, principal: ada, timeout: 10.seconds).status.should eq "completed"
      expect_raises(Azu::Runs::Refused, /not waiting/) { Azu::Runs.approve(id, "ship", principal: person("cy", ["deployer"])) }
    end
  end

  it "retries a step that failed, and fails the run on an error that says not to" do
    with_worker do
      AzuSpecRunFlaky.calls = 0
      flaky = Azu::Runs.start("spec-flaky", nil, principal: ada)
      status = Azu::Runs.wait(flaky, principal: ada, timeout: 10.seconds)
      status.status.should eq "completed"
      status.steps.first.attempts.should eq 2

      broken = Azu::Runs.start("spec-broken", nil, principal: ada)
      status = Azu::Runs.wait(broken, principal: ada, timeout: 10.seconds)
      status.status.should eq "failed"
      status.steps.first.attempts.should eq 1
      status.error.should eq "the input is wrong"
    end
  end

  it "picks a run up in a new worker after the one that ran it stopped" do
    id = with_worker do
      Azu::Runs.start("spec-deploy", {n: 5}, principal: ada).tap { |started| waiting_on(started, "ship", ada) }
    end
    Azu::Runs.approve(id, "ship", principal: bob)
    with_worker do
      Azu::Runs.wait(id, principal: ada, timeout: 10.seconds).status.should eq "completed"
      Azu::Runs.output(id, principal: ada).not_nil!["double"].should eq 10
    end
  end

  it "shows a run only to who started it, the person an agent acts for, and whom config.visible lets" do
    with_worker do
      id = Azu::Runs.start("spec-gated", nil, principal: agent("agent-9", for: ada))
      waiting_on(id, "ship", ada)
      Azu::Runs.status(id, principal: bob).should be_nil
      Azu::Runs.list(principal: bob).map(&.id).should_not contain id
      Azu::Runs.list(principal: ada).map(&.id).should contain id
      Azu::Runs.status(id, principal: agent("agent-3", for: ada)).should be_nil
      expect_raises(Azu::Runs::NotFound) { Azu::Runs.cancel(id, principal: bob) }

      Azu::Runs.config.visible = ->(principal : Azu::Auth::Principal, _actor : Azu::Runs::Actor?) { principal.has_role?("ops") }
      begin
        Azu::Runs.status(id, principal: person("oz", ["ops"])).should_not be_nil
      ensure
        Azu::Runs.config.visible = nil
      end
      Azu::Runs.cancel(id, principal: ada).should be_true
      Azu::Runs.wait(id, principal: ada, timeout: 10.seconds).status.should eq "cancelled"
    end
  end

  it "stops a run whose actor config.actor_check refuses" do
    with_worker do
      Azu::Runs.config.actor_check = ->(actor : Azu::Runs::Actor) { actor.id != "revoked" }
      begin
        id = Azu::Runs.start("spec-flaky", nil, principal: person("revoked"))
        status = Azu::Runs.wait(id, principal: person("revoked"), timeout: 10.seconds)
        status.status.should eq "failed"
        status.error.not_nil!.should contain "may no longer act"
      ensure
        Azu::Runs.config.actor_check = nil
      end
    end
  end

  it "feeds the development tools the newest runs: names, states and who started them, never the input" do
    with_worker do
      id = Azu::Runs.start("spec-deploy", {n: 7}, principal: agent("agent-3", for: ada))
      waiting_on(id, "ship", ada)

      Azu::Instrumentation.runs.should_not be_nil
      row = Azu::Instrumentation.runs.not_nil!.call.find!(&.id.== id)
      row.name.should eq "spec-deploy"
      row.status.should eq "running"
      row.actor.should eq "agent-3"
      row.agent.should be_true
      row.waiting.should eq "ship"
      row.started_at.should_not be_nil
      Azu::Runs.cancel(id, principal: ada)
    end
  end
end
