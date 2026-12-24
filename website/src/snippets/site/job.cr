struct ReceiptJob
  include JoobQ::Job

  @queue = "default"
  @retries = 3 # then the job moves to the dead letters

  getter order_id : Int64

  def initialize(@order_id : Int64)
  end

  def perform
    Log.info { "receipt for order #{order_id}" }
  end
end

ReceiptJob.enqueue(order_id: 42_i64)
ReceiptJob.delay(for: 5.minutes, order_id: 42_i64)
