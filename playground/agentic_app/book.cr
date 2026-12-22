require "json"
require "../../src/azu/contract/contract"

# The expenses an agent files for a person, and what happened to each. In memory, behind one mutex: the example is
# about the framework, not about storage.
module Expenses
  enum State
    Submitted
    Approved
    Paying
    Paid
    Rejected
    Withdrawn
    Refunded
  end

  class Expense
    include JSON::Serializable

    getter id : Int64
    getter person : String
    getter agent : String
    getter amount_cents : Int64
    getter description : String
    property category : String? = nil
    property state : State = State::Submitted

    def initialize(@id, @person, @agent, @amount_cents, @description)
    end

    # The run that decides this expense: one per expense, so starting it twice does nothing.
    def run_id : String
      "expense-#{id}"
    end
  end

  # The payment provider: in this example it only remembers what it sent. A real one is a network call, which is
  # why `send` takes time (and why, under the simulator, other fibers run meanwhile).
  class Payments
    def initialize(@latency : Time::Span = 5.milliseconds)
      @sent = [] of Int64
      @mutex = Mutex.new
    end

    # The expenses money went out for, in order.
    def sent : Array(Int64)
      @mutex.synchronize { @sent.dup }
    end

    def send(expense : Expense) : Nil
      sleep @latency
      @mutex.synchronize { @sent << expense.id }
    end

    def refund(expense : Expense) : Nil
      @mutex.synchronize { @sent.delete(expense.id) }
    end
  end

  class Book
    include Azu::Contract

    # True to pay the way the first version did: check, call the provider, then write. `sim.cr` finds the race.
    property? racy : Bool = false
    # Called after every change of state, with the expense: the app broadcasts it to the open status pages.
    property on_change : Proc(Expense, Nil)? = nil
    getter payments : Payments

    # Money only goes out for an expense the book says is paid.
    invariant(:pay, :refund, :withdraw) { paid_out_matches? }

    def initialize(@payments : Payments = Payments.new)
      @expenses = {} of Int64 => Expense
      @next_id = 0_i64
      @mutex = Mutex.new
    end

    def submit(person : String, agent : String, amount_cents : Int64, description : String) : Expense
      expense = @mutex.synchronize do
        @next_id += 1
        @expenses[@next_id] = Expense.new(@next_id, person, agent, amount_cents, description)
      end
      changed(expense)
    end

    def find(id : Int64) : Expense?
      @mutex.synchronize { @expenses[id]? }
    end

    def all : Array(Expense)
      @mutex.synchronize { @expenses.values }
    end

    def categorize(id : Int64, category : String?) : Nil
      transition(id) { |expense| expense.category = category; true }
    end

    def approve(id : Int64) : Bool
      transition(id) { |expense| move(expense, State::Submitted, State::Approved) }
    end

    def reject(id : Int64) : Bool
      transition(id) { |expense| move(expense, State::Submitted, State::Rejected) }
    end

    # The agent takes the expense back. Too late once the payment has started.
    def withdraw(id : Int64) : Bool
      transition(id) do |expense|
        next false unless expense.state.submitted? || expense.state.approved?
        expense.state = State::Withdrawn
        true
      end
    end

    # Pays an approved expense once. The state moves to Paying before the provider is called, under the lock, so a
    # withdrawal that arrives during the call is refused.
    def pay(id : Int64) : Bool
      return pay_racy(id) if racy?
      expense = find(id) || return false
      return false unless transition(id) { |found| move(found, State::Approved, State::Paying) }
      @payments.send(expense)
      transition(id) { |found| move(found, State::Paying, State::Paid) }
    end

    # The planted bug: it checks, then calls the provider, then writes. A withdrawal during the call succeeds, and
    # the payment goes out anyway.
    private def pay_racy(id : Int64) : Bool
      expense = find(id) || return false
      return false unless expense.state.approved?
      @payments.send(expense)
      transition(id) { |found| found.state = State::Paid; true }
    end

    # Undoes a payment (the run's compensation when a later step fails).
    def refund(id : Int64) : Bool
      expense = find(id) || return false
      return false unless transition(id) { |found| move(found, State::Paid, State::Refunded) }
      @payments.refund(expense)
      true
    end

    # Every paid expense was sent, and nothing was sent that is not paid or being paid.
    def paid_out_matches? : Bool
      sent = @payments.sent.to_set
      @mutex.synchronize do
        paid = @expenses.values.select(&.state.paid?).map(&.id).to_set
        paying = @expenses.values.select(&.state.paying?).map(&.id).to_set
        paid.subset_of?(sent) && sent.subset_of?(paid | paying)
      end
    end

    private def move(expense : Expense, from : State, to : State) : Bool
      return false unless expense.state == from
      expense.state = to
      true
    end

    private def transition(id : Int64, & : Expense -> Bool) : Bool
      expense = nil
      done = @mutex.synchronize do
        found = @expenses[id]? || next false
        expense = found
        yield found
      end
      expense.try { |changed_expense| changed(changed_expense) } if done
      done
    end

    private def changed(expense : Expense) : Expense
      @on_change.try(&.call(expense))
      expense
    end
  end
end
