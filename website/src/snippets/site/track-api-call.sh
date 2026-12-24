curl -X POST localhost:4000/products -H "Content-Type: application/json" \
  -d '{"name":"Lamp","price_cents":4900}'
# 201 {"id":1,"name":"Lamp","price_cents":4900}

curl -X POST localhost:4000/products -H "Content-Type: application/json" \
  -H "Accept: application/json" -d '{"name":"","price_cents":4900}'
# 422 {"type":"about:blank","title":"Validation Error","status":422, ...
#      "errors":{"name":["Invalid field: name"]},"instance":"/products"}
