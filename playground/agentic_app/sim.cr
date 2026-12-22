# The race between paying an expense and withdrawing it, and the simulation that finds it.
#
#   crystal build playground/agentic_app/sim.cr -Dazu_sim -o bin/expenses_sim
#   EXPENSES_RACY=1 bin/expenses_sim --seeds 200   # the first version of Book#pay: finds a seed where a withdrawn
#                                                  # expense is paid anyway
#   bin/expenses_sim --replay 0x... --trace-json   # the timeline of that universe
#   bin/expenses_sim --seeds 200 --chaos           # Book#pay as it is: green
#
# The payment provider takes time (a network call), and while it works other fibers run: an agent's withdrawal can
# land between the check and the write. The simulator decides, from the seed, which fiber runs at each such point,
# so it tries orders a test on a laptop rarely meets, and replays the one that broke.
require "../../src/azu/sim/sim"
require "./book"

module ExpensesSim
  EXPENSES = 6

  class_property book : Expenses::Book = Expenses::Book.new
  # The withdrawals the agent was told succeeded.
  class_getter confirmed = Set(Int64).new
end

Azu::Sim.setup do
  ExpensesSim.book = Expenses::Book.new(Expenses::Payments.new(5.milliseconds))
  ExpensesSim.book.racy = ENV["EXPENSES_RACY"]? == "1"
  ExpensesSim.confirmed.clear
  ExpensesSim::EXPENSES.times do |index|
    expense = ExpensesSim.book.submit("ada", "expense-agent", 1_000_i64 + index, "Taxi #{index}")
    ExpensesSim.book.approve(expense.id)
  end
end

# For every expense, the run's reimburse step pays it while the agent, a moment later, withdraws it.
Azu::Sim.scenario "pay or withdraw" do |sim|
  sim.concurrently(ExpensesSim::EXPENSES * 2) do |index|
    id = (index // 2 + 1).to_i64
    if index.even?
      ExpensesSim.book.pay(id)
    else
      sleep sim.rand(0..8).milliseconds
      ExpensesSim.confirmed << id if ExpensesSim.book.withdraw(id)
    end
  end
end

Azu::Sim.invariant "Expenses#withdrawn_is_never_paid" do
  paid = ExpensesSim.book.payments.sent.select { |id| ExpensesSim.confirmed.includes?(id) }
  paid.empty? || "expense #{paid.first} was withdrawn, and the agent was told so, but it was paid"
end

Azu::Sim.invariant "Expenses#paid_once" do
  sent = ExpensesSim.book.payments.sent
  sent.size == sent.uniq.size || "an expense was paid twice: #{sent.tally.select { |_, count| count > 1 }.keys}"
end

Azu::Sim.main
