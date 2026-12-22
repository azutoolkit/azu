# start a run; keep its id with the order
id = worker.client.start("order-review", {order_id: 42_i64})

# later, from an authenticated endpoint, once a person has decided
worker.client.signal(id, "approve", {approved: true})

worker.client.query(id, "approval")["approved"].as_bool # => true
worker.client.result(id, timeout: 10.seconds)["complete"].as_s
# => "Approved order 42"
