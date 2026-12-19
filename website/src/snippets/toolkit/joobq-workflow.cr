require "joobq/pro"

include JoobQPro::Workflows::DSL

Checkout = workflow "checkout", timeout: 15.minutes do
  step :charge, ChargeCard, input: {amount: input(:amount)},
    retry: retry_policy(attempts: 3, initial: 1.second)
  wait_for :approval, signal: :approve, timeout: 1.hour
end

worker = JoobQPro::Workflows::Worker.new.register(Checkout).start
