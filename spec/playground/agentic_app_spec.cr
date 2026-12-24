require "../spec_helper"
require "../../src/azu/testing/testing"
require "../../src/azu/spark/testing"
require "../../src/azu/contract/check"
require "../../src/azu/ai/testing"
# azu/verify before azu/runs on purpose: its run checks must still see the runs (`macro finished`).
require "../../src/azu/verify/verify"
require "../../playground/agentic_app/server"

# The expense approvals example (playground/agentic_app), driven the way an agent and a person drive it. Its runs go
# to a Redis namespace of their own, over a pool of their own (other specs kill the shared pool's connections).
private EXPENSES_NAMESPACE = "azuexpensespec#{Random.rand(1_000_000)}"
private EXPENSES_TRANSPORT = JoobQ::RedisStore.new(pool_size: 10)

private module ExpensesSpec
  ADA   = Azu::Auth::Identity.new("ada", permissions: ["expenses:submit"])
  BOB   = Azu::Auth::Identity.new("bob", roles: ["approver"])
  AGENT = Azu::Auth::Agent.new("expense-agent", permissions: ["expenses:submit"], delegator: ADA)
  # An agent that acts for nobody: the write tools refuse it.
  LONE = Azu::Auth::Agent.new("lone-agent")

  AGENT_TOKEN = Azu::Auth::AgentToken.generate("exp_")
  LONE_TOKEN  = Azu::Auth::AgentToken.generate("exp_")
  ADA_TOKEN   = Random::Secure.urlsafe_base64(24)
  BOB_TOKEN   = Random::Secure.urlsafe_base64(24)

  class_getter app : Azu::App = Expenses.app({ADA_TOKEN => ADA.as(Azu::Auth::Principal), BOB_TOKEN => BOB.as(Azu::Auth::Principal)})

  def self.client(token : String? = nil) : Azu::Testing::Client
    agents = {Azu::Auth::AgentToken.digest(AGENT_TOKEN) => AGENT, Azu::Auth::AgentToken.digest(LONE_TOKEN) => LONE}
    client = Azu::Testing::Client.new(app, Expenses.handlers(app, agents))
    client.headers["Authorization"] = "Bearer #{token}" if token
    client
  end

  def self.mcp(client : Azu::Testing::Client, method : String, params) : JSON::Any
    client.post("/mcp", json: {jsonrpc: "2.0", id: 1, method: method, params: params}).json
  end

  def self.submit(description : String, amount : Int64 = 4_200_i64) : Int64
    result = mcp(client(AGENT_TOKEN), "tools/call", {name: "expenses_submit", arguments: {amount_cents: amount, description: description}})["result"]
    raise "expenses_submit failed: #{result.to_json}" if result["isError"]?.try(&.as_bool)
    result["structuredContent"]["id"].as_i64
  end

  def self.status(id : Int64) : Azu::Runs::Status
    Azu::Runs.status("expense-#{id}", principal: ADA).not_nil!
  end

  def self.until(what : String, &condition : -> Bool) : Nil
    deadline = Time.instant + 10.seconds
    until condition.call
      raise "#{what} did not happen" if Time.instant > deadline
      sleep 20.milliseconds
    end
  end

  def self.decide(id : Int64, approve : Bool, token : String = BOB_TOKEN) : Azu::Testing::Response
    client(token).post("/expenses/#{id}/decision", json: {approve: approve})
  end

  def self.with_worker(&)
    worker = Azu::Runs.worker(activity_workers: 2, orchestrators: 1, scheduler: false, transport: EXPENSES_TRANSPORT)
    worker.start
    begin
      yield
    ensure
      worker.stop
    end
  end
end

describe "the expense approvals example" do
  before_each do
    Azu::Runs.store = JoobQPro::Workflows::Store.new(EXPENSES_TRANSPORT.redis, namespace: EXPENSES_NAMESPACE)
    Expenses.ledger_down = false
  end

  it "passes the checks an app must pass to start" do
    ExpensesSpec.app.validate_pipeline!(Expenses.handlers(ExpensesSpec.app, {} of String => Azu::Auth::Agent))
  end

  it "offers agents the three tools, and only behind the gate" do
    tools = ExpensesSpec.mcp(ExpensesSpec.client(ExpensesSpec::AGENT_TOKEN), "tools/list", {} of String => String)["result"]["tools"].as_a
    tools.map(&.["name"].as_s).sort.should eq %w[expenses_get expenses_submit expenses_withdraw]
    submit = tools.find! { |tool| tool["name"] == "expenses_submit" }
    submit["inputSchema"]["properties"]["amount_cents"]["minimum"].should eq 1

    ExpensesSpec.client.post("/mcp", json: {jsonrpc: "2.0", id: 1, method: "tools/list"}).status_code.should eq 401
    ExpensesSpec.client.post("/mcp/", json: {jsonrpc: "2.0", id: 1, method: "tools/list"}).status_code.should eq 401
    ExpensesSpec.client(ExpensesSpec::ADA_TOKEN).post("/mcp", json: {jsonrpc: "2.0", id: 1, method: "tools/list"}).status_code.should eq 401
  end

  it "answers a client of protocol 2026-07-28, behind the same gate" do
    call = {jsonrpc: "2.0", id: 1, method: "tools/call", params: {
      name: "expenses_submit", arguments: {amount_cents: 1_500, description: "train"},
      _meta: {
        "io.modelcontextprotocol/protocolVersion":    "2026-07-28",
        "io.modelcontextprotocol/clientInfo":         {name: "ExampleClient", version: "1.0.0"},
        "io.modelcontextprotocol/clientCapabilities": {} of String => String,
      },
    }}.to_json
    headers = HTTP::Headers{"Content-Type" => "application/json", "MCP-Protocol-Version" => "2026-07-28",
                            "Mcp-Method" => "tools/call", "Mcp-Name" => "expenses_submit"}

    result = ExpensesSpec.client(ExpensesSpec::AGENT_TOKEN).post("/mcp", headers: headers, body: call).json["result"]
    result["resultType"].should eq "complete"
    result["isError"].should be_false
    ExpensesSpec.status(result["structuredContent"]["id"].as_i64).should_not be_nil

    ExpensesSpec.client.post("/mcp", headers: headers, body: call).status_code.should eq 401
  end

  it "refuses an agent that acts for nobody, and never lets an agent decide" do
    result = ExpensesSpec.mcp(ExpensesSpec.client(ExpensesSpec::LONE_TOKEN), "tools/call",
      {name: "expenses_submit", arguments: {amount_cents: 100, description: "taxi"}})["result"]
    result["isError"].should be_true
    result["content"][0]["text"].as_s.should contain "only for a person who gave it the scope"

    ExpensesSpec.decide(1_i64, true, ExpensesSpec::AGENT_TOKEN).status_code.should eq 401
    ExpensesSpec.decide(1_i64, true, ExpensesSpec::ADA_TOKEN).status_code.should eq 403
  end

  it "classifies with the model once, waits for an approver, pays once and books it" do
    events = [] of Azu::Instrumentation::LLMEvent
    listening = true
    Azu::Instrumentation.on_llm(-> { listening }) { |event| events << event }
    ExpensesSpec.with_worker do
      id = ExpensesSpec.submit("Train to Lisbon for the offsite")
      ExpensesSpec.until("the review wait") { ExpensesSpec.status(id).waiting.try(&.step) == "review" }
      Expenses.book.find(id).not_nil!.category.should eq "travel"

      ExpensesSpec.decide(id, true).status_code.should eq 200
      ExpensesSpec.until("the run's end") { ExpensesSpec.status(id).done? }

      ExpensesSpec.status(id).status.should eq "completed"
      Expenses.book.find(id).not_nil!.state.should eq Expenses::State::Paid
      Expenses.book.payments.sent.count(id).should eq 1
      Expenses.ledger.should contain id
      events.select { |event| event.run_id == "expense-#{id}" }.map(&.outcome).should eq ["ok"]
      events.map(&.inspect).join.should_not contain "Lisbon"
    end
  ensure
    listening = false
  end

  it "refunds and clears the category when booking fails after the payment" do
    ExpensesSpec.with_worker do
      id = ExpensesSpec.submit("Lunch with a customer")
      ExpensesSpec.until("the review wait") { ExpensesSpec.status(id).waiting.try(&.step) == "review" }
      Expenses.ledger_down = true
      ExpensesSpec.decide(id, true)
      ExpensesSpec.until("the compensations") { Expenses.book.find(id).not_nil!.state.refunded? && Expenses.book.find(id).not_nil!.category.nil? }
      # The compensations write to the book before the engine records the run as failed.
      ExpensesSpec.until("the run's end") { ExpensesSpec.status(id).done? }

      ExpensesSpec.status(id).status.should eq "failed"
      Expenses.book.payments.sent.should_not contain id
    end
  end

  it "lets the agent withdraw an expense before it is paid, and stops its run" do
    ExpensesSpec.with_worker do
      id = ExpensesSpec.submit("New monitor")
      ExpensesSpec.until("the review wait") { ExpensesSpec.status(id).waiting.try(&.step) == "review" }
      result = ExpensesSpec.mcp(ExpensesSpec.client(ExpensesSpec::AGENT_TOKEN), "tools/call", {name: "expenses_withdraw", arguments: {id: id}})["result"]
      result["structuredContent"]["state"].should eq "withdrawn"
      ExpensesSpec.until("the cancellation") { ExpensesSpec.status(id).done? }

      ExpensesSpec.status(id).status.should eq "cancelled"
      ExpensesSpec.decide(id, true).status_code.should eq 409
    end
  end

  it "answers what its contract says, at every edge of the submit rules" do
    report = Azu::Contract.check(ExpensesSpec.client(ExpensesSpec::AGENT_TOKEN), Expenses::SubmitRequest, "POST", "/api/expenses", seed: 11, count: 30)
    report.ok?.should be_true, failure_message: report.to_s
    report.cases.count(&.valid?.!).should be > 5
  end

  it "passes the model checks: its run, and the access rules of its routes" do
    findings = Azu::Verify.findings(ExpensesSpec.app).select do |finding|
      finding.subject.starts_with?("expense-approval") || finding.subject.includes?("expenses")
    end
    findings.map(&.line).should eq [] of String
  end

  it "files an expense for ada who asks in plain words, and asks ada before it withdraws one" do
    replies = [
      Azu::AI.use("expenses_submit", {amount_cents: 1_250, description: "Lunch in Porto"}),
      Azu::AI::Reply.new(Azu::AI::Answer.new("I filed your lunch."), Azu::AI::Stop::Finished),
    ]
    model = Azu::AI.fake { replies.shift }
    ada = ExpensesSpec.client(ExpensesSpec::ADA_TOKEN)
    done = ada.post("/helper", json: {text: "File my lunch in Porto, 12.50"}).json
    {done["text"], done["state"], done["calls"]}.should eq({"I filed your lunch.", "finished", [{"tool" => "Submit an expense", "outcome" => "ok"}]})
    filed = JSON.parse(model.requests.last.messages.last.results.first.text)
    id = filed["id"].as_i64
    expense = Expenses.book.find(id).not_nil!
    {expense.person, expense.amount_cents, expense.state.to_s}.should eq({"ada", 1_250, "Submitted"})

    replies << Azu::AI.use("expenses_withdraw", {id: id})
    replies << Azu::AI::Reply.new(Azu::AI::Answer.new("It is withdrawn."), Azu::AI::Stop::Finished)
    waiting = ada.post("/helper", json: {text: "Take it back"}).json
    waiting["pending"].should eq [{"tool" => "Withdraw an expense", "arguments" => {"id" => id}}]
    Expenses.book.find(id).not_nil!.state.submitted?.should be_true

    answer = {question: waiting["question"].as_s, approve: true}
    ExpensesSpec.client(ExpensesSpec::BOB_TOKEN).post("/helper/decision", json: answer).status_code.should eq 409
    ada.post("/helper/decision", json: answer).json["text"].should eq "It is withdrawn."
    Expenses.book.find(id).not_nil!.state.withdrawn?.should be_true
    ada.post("/helper/decision", json: answer).status_code.should eq 409
  ensure
    Azu::AI.unfake
  end

  it "says no more than that the helper cannot answer, and sorts with the model when there is a key" do
    model = Azu::AI.fake { raise Azu::AI::Rejected.new("the key ends in 1234") }
    refused = ExpensesSpec.client(ExpensesSpec::BOB_TOKEN).post("/helper", json: {text: "Hello"})
    {refused.status_code, refused.body.includes?("1234"), model.requests.size}.should eq({503, false, 1})

    stand_in = Expenses.model
    Expenses.model = nil
    Azu::AI.fake { %({"category":"travel"}) }
    ExpensesSpec.with_worker do
      id = ExpensesSpec.submit("Tram")
      ExpensesSpec.until("the category") { Expenses.book.find(id).not_nil!.category == "travel" }
    end
  ensure
    Expenses.model = stand_in if stand_in
    Azu::AI.unfake
  end

  it "shows the state live" do
    expense = Expenses.book.submit("ada", "expense-agent", 900_i64, "Coffee")
    Azu::Spark::Testing.mount(Expenses::Status, session: {"expense" => expense.id.to_s}) do |view|
      view.html.should contain "submitted"
      Expenses.book.approve(expense.id)
      view.settle(10.milliseconds)
      view.html.should contain "approved"
    end
  end
end
