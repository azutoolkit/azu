account = Account.new
account.withdraw(3) # => 7

account.withdraw(-1)
# raises Azu::Contract::Violation:
# Account#withdraw expects amount > 0 did not hold

account.withdraw(50)
# raises Azu::Contract::Violation:
# Account invariant balance >= 0 (after #withdraw) did not hold
