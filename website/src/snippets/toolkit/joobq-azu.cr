require "azu"
require "azu/joobq"

struct ReceiptJob
  include JoobQ::Job
  include Azu::Jobs::Traced

  getter order_id : Int64

  def initialize(@order_id : Int64)
  end

  def perform
  end
end

struct CreateOrder
  include Azu::Endpoint(Azu::Request, Azu::Response::Empty)

  post "/orders"

  def call : Azu::Response::Empty
    Azu::Jobs.enqueue_later(ReceiptJob.new(42_i64)) # held; enqueued when the answer is below 400
    status 201
    Azu::Response::Empty.new
  end
end

handlers = [
  Azu::Handler::Rescuer.new,
  Azu::Jobs::Handler.new, # outside Azu::CQL::Middleware, so after its commit
] of HTTP::Handler
