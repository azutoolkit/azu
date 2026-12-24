# Expense approvals: an agent files an expense for the person it works for, a model sorts it, a person with the
# approver role decides, and the money goes out once. Every piece of Azu's agent support appears once:
#
# - the MCP tools `expenses_submit`, `expenses_get` and `expenses_withdraw` behind `Handler::AgentGate`, open only to
#   an agent acting for a person (`require_delegation`), with a request contract the tool's schema comes from;
# - the durable run `expense-approval`: the model step through `Azu::LLM.call` (replayed, not asked again, when the
#   step is retried), an `approval` only a person may give, the payment, and compensations when a later step fails;
# - the helper on the app's own page (`helper.cr`): a person asks in plain words, and a model uses the same tools for
#   them through `Azu::AI::Assistant`;
# - a Spark component that shows the expense's state live;
# - `sim.cr`, which finds the race between paying and withdrawing in the first version of `Book#pay`.
#
# `server.cr` builds the app and its handlers, and `app.cr` boots it. The tutorial
# `docs/tutorials/build-an-agentic-app.md` builds it step by step.
require "../../src/azu"
require "../../src/azu/runs/runs"
require "../../src/azu/mcp/mcp"
require "../../src/azu/ai/ai"
require "./book"

module Expenses
  # What the model was asked about an expense: one word, and what it cost.
  record Answer, category : String, tokens_in : Int32, tokens_out : Int32

  CATEGORIES = %w[travel meals equipment other]

  # What a model answers when it sorts an expense.
  struct Sorted
    include Azu::Request

    getter category : String

    validate category, in: CATEGORIES
  end

  # The model behind the `classify` step when there is no key: a stand-in that reads keywords, so the example runs for
  # everybody. `app.cr` sets it to nil when `AI_API_KEY` is set, and `Azu::AI` is asked.
  class_property model : Proc(String, Answer)? = ->(prompt : String) {
    text = prompt.downcase
    category = if text =~ /flight|train|taxi|hotel/
                 "travel"
               elsif text =~ /lunch|dinner|coffee/
                 "meals"
               elsif text =~ /laptop|monitor|keyboard/
                 "equipment"
               else
                 "other"
               end
    Answer.new(category, prompt.size // 4, 1)
  }
  class_getter book : Book = Book.new

  # What a ledger outside the app says when the expense is booked. `ledger_down` makes it refuse, to show the
  # compensations run.
  class_property? ledger_down : Bool = false
  class_getter ledger = [] of Int64

  # ---- requests and responses --------------------------------------------------------------------------------

  struct SubmitRequest
    include Azu::Request

    @[Azu::Doc("The amount in cents: 1250 is 12.50")]
    getter amount_cents : Int64 = 0_i64
    @[Azu::Doc("What the money was spent on, as the receipt says")]
    getter description : String = ""

    validate amount_cents, gte: 1, lte: 500_000
    validate description, presence: true, size: 3..200
  end

  struct ExpenseRequest
    include Azu::Request

    @[Azu::Doc("The expense's id, as expenses_submit returned it")]
    getter id : Int64 = 0_i64
  end

  # The body of a decision; the expense is the path's `:id`.
  struct DecisionRequest
    include Azu::Request

    getter approve : Bool = false
    getter note : String = ""

    validate note, size: 0..500
  end

  struct ExpenseView
    include Azu::Response
    include JSON::Serializable

    getter id : Int64
    getter state : String
    getter category : String?
    getter amount_cents : Int64
    getter description : String

    def initialize(expense : Expense)
      @id = expense.id
      @state = expense.state.to_s.downcase
      @category = expense.category
      @amount_cents = expense.amount_cents
      @description = expense.description
    end

    def render
      to_json
    end
  end

  # ---- what agents call ----------------------------------------------------------------------------------------

  # Who an expense belongs to: the person an agent acts for, or the person calling.
  def self.person(principal : Azu::Auth::Principal) : String
    principal.as?(Azu::Auth::Agent).try(&.delegator).try(&.id) || principal.id
  end

  # The expense `id` if `principal` may see it, else 404 (an expense of someone else is not said to exist).
  def self.visible!(id : Int64, principal : Azu::Auth::Principal) : Expense
    expense = book.find(id)
    return expense if expense && (expense.person == person(principal) || principal.has_role?("approver"))
    raise Azu::Response::NotFound.new("/api/expenses/#{id}")
  end

  struct SubmitEndpoint
    include Azu::Endpoint(SubmitRequest, ExpenseView)

    post "/api/expenses"
    description "File an expense for the person you act for. A person with the approver role decides it."
    require_delegation "expenses:submit"
    mcp_tool "expenses_submit", title: "Submit an expense", idempotent: false

    def call : ExpenseView
      content_type "application/json"
      agent = principal!
      expense = Expenses.book.submit(Expenses.person(agent), agent.id, submit_request.amount_cents,
        submit_request.description)
      Azu::Runs.start("expense-approval", {id: expense.id}, principal: agent, id: expense.run_id)
      status 201
      ExpenseView.new(expense)
    end
  end

  struct ShowEndpoint
    include Azu::Endpoint(ExpenseRequest, ExpenseView)

    get "/api/expenses/:id"
    description "Read an expense and where it stands: submitted, approved, paid, rejected or withdrawn."
    mcp_tool "expenses_get", title: "Read an expense"

    def call : ExpenseView
      content_type "application/json"
      ExpenseView.new(Expenses.visible!(expense_request.id, principal!))
    end
  end

  struct WithdrawEndpoint
    include Azu::Endpoint(ExpenseRequest, ExpenseView)

    delete "/api/expenses/:id"
    description "Take back an expense before it is paid. Refused once the payment has started."
    require_delegation "expenses:submit"
    mcp_tool "expenses_withdraw", title: "Withdraw an expense"

    def call : ExpenseView
      content_type "application/json"
      expense = Expenses.visible!(expense_request.id, principal!)
      unless Expenses.book.withdraw(expense.id)
        raise Azu::Response::Error.new("Too late to withdraw", HTTP::Status::CONFLICT,
          ["expense #{expense.id} is #{expense.state.to_s.downcase}"])
      end
      Azu::Runs.cancel(expense.run_id, principal: principal!, reason: "withdrawn")
      ExpenseView.new(expense)
    end
  end

  # ---- what people call ----------------------------------------------------------------------------------------

  struct DecideEndpoint
    include Azu::Endpoint(DecisionRequest, ExpenseView)

    post "/expenses/:id/decision"
    require_role :approver
    humans_only!

    def call : ExpenseView
      content_type "application/json"
      id = params.path["id"]?.try(&.to_i64?) || raise Azu::Response::NotFound.new("/expenses")
      expense = Expenses.visible!(id, principal!)
      Azu::Runs.approve(expense.run_id, "review", principal: principal!, approve: decision_request.approve,
        note: decision_request.note.presence)
      Expenses.book.reject(expense.id) unless decision_request.approve
      ExpenseView.new(expense)
    rescue ex : Azu::Runs::Refused
      raise Azu::Response::Error.new("Cannot decide", HTTP::Status::CONFLICT, [ex.message.to_s])
    end
  end

  # ---- the run -------------------------------------------------------------------------------------------------

  struct RunInput
    include JSON::Serializable
    getter id : Int64
  end

  # Asks the model for the category. Through `Azu::LLM.call`, so the call is counted (by the prompt's digest, never
  # its text) and, inside this step, asked once: a retry gets the same answer.
  class Classify
    def perform(input : RunInput, context : JoobQPro::Workflows::ActivityContext) : String
      expense = Expenses.book.find(input.id) || raise JoobQPro::Workflows::NonRetryableError.new("no expense #{input.id}")
      prompt = "Sort this expense into one of #{CATEGORIES.join(", ")}: #{expense.description}"
      category = if stand_in = Expenses.model
                   Azu::LLM.call(model: "expenses-classifier", prompt: prompt) do |call|
                     answer = stand_in.call(prompt)
                     call.tokens(answer.tokens_in, answer.tokens_out)
                     answer.category
                   end
                 else
                   Azu::AI.ask(Sorted, prompt).category
                 end
      Expenses.book.categorize(input.id, CATEGORIES.includes?(category) ? category : "other")
      category
    end
  end

  class Unclassify
    def perform(input : RunInput, context : JoobQPro::Workflows::ActivityContext) : Bool
      Expenses.book.categorize(input.id, nil)
      true
    end
  end

  # Pays once the approver said yes. An expense withdrawn meanwhile is not paid, and the run stops.
  class Reimburse
    def perform(input : RunInput, context : JoobQPro::Workflows::ActivityContext) : Bool
      Expenses.book.approve(input.id)
      return true if Expenses.book.find(input.id).try(&.state.paid?)
      Expenses.book.pay(input.id) || raise JoobQPro::Workflows::NonRetryableError.new("expense #{input.id} was not paid: it is no longer approved")
    end
  end

  class Refund
    def perform(input : RunInput, context : JoobQPro::Workflows::ActivityContext) : Bool
      Expenses.book.refund(input.id)
    end
  end

  # Books the payment in the ledger. When the ledger refuses, the run fails and its compensations run: the payment
  # is refunded and the category cleared.
  class Record
    def perform(input : RunInput, context : JoobQPro::Workflows::ActivityContext) : Bool
      raise JoobQPro::Workflows::NonRetryableError.new("the ledger is down") if Expenses.ledger_down?
      Expenses.ledger << input.id unless Expenses.ledger.includes?(input.id)
      true
    end
  end

  Azu::Runs.define "expense-approval", timeout: 7.days do
    step :classify, Classify, retry: retry_policy(attempts: 3, initial: 50.milliseconds), compensate: compensation(Unclassify)
    approval :review, by: Azu::Access.role("approver"), timeout: 2.days
    step :reimburse, Reimburse, input: input, compensate: compensation(Refund)
    step :record, Record, input: input
  end
end
