# A run that survives its worker: it waits for a person's approval, the worker stops, a new one picks the run up.
#
#     crystal run playground/runs_example.cr   (needs Redis: REDIS_URL, or localhost:6379)
require "../src/azu"
require "../src/azu/runs/runs"

struct ExampleOrder
  include JSON::Serializable
  getter order_id : Int64
end

class ExamplePrepare
  def perform(input : ExampleOrder, context : JoobQPro::Workflows::ActivityContext) : String
    "order #{input.order_id} packed"
  end
end

class ExampleShip
  def perform(input : JSON::Any, context : JoobQPro::Workflows::ActivityContext) : String
    "shipped for #{Azu::Runs.current.actor.try(&.id)}, approved by #{input["by"]}"
  end
end

Azu::Runs.store = JoobQPro::Workflows::Store.new(JoobQ::RedisStore.instance.redis, namespace: "azuplayground")
Azu::Runs.define "ship-order", timeout: 1.minute do
  step :prepare, ExamplePrepare
  approval :ship, timeout: 30.seconds
  step :send, ExampleShip, input: output(:ship)
end

agent = Azu::Auth::Agent.new("agent-1", delegator: Azu::Auth::Identity.new("ada"))
person = Azu::Auth::Identity.new("bob")

first = Azu::Runs.worker(activity_workers: 1, orchestrators: 1, scheduler: false).start
id = Azu::Runs.start("ship-order", {order_id: 42_i64}, principal: agent)
until Azu::Runs.status(id, principal: agent).try(&.waiting)
  sleep 20.milliseconds
end
puts "#{id} waits for an approval; stopping its worker"
first.stop

Azu::Runs.approve(id, "ship", principal: person, note: "address checked")
second = Azu::Runs.worker(activity_workers: 1, orchestrators: 1, scheduler: false).start
status = Azu::Runs.wait(id, principal: agent, timeout: 10.seconds)
puts "#{status.status}: #{Azu::Runs.output(id, principal: agent).try(&.["send"])}"
second.stop
JoobQPro.shutdown
JoobQ.shutdown
