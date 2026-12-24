require "azu/contract"

class Account
  include Azu::Contract

  getter balance : Int32 = 10

  expects(:withdraw) { amount > 0 }
  ensures(:withdraw, old: balance) { |left, was| left == was - amount }
  invariant { balance >= 0 }

  def withdraw(amount : Int32) : Int32
    @balance -= amount
  end
end
