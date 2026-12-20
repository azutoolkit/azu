require "joobq/pro"
include JoobQPro::Workflows::DSL

OrderReview = workflow "order-review", timeout: 1.minute do
  wait_for :approval, signal: :approve, timeout: 30.seconds
  step :complete, CompleteApprovedOrder,
    input: {order_id: input(:order_id), approved: output(:approval, :approved)}
  query :approval, output(:approval)
end

worker = JoobQPro::Workflows::Worker.new.register(OrderReview).start
