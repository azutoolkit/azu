Rails.application.routes.draw do
  get "plaintext", to: "bench#plaintext"
  get "json", to: "bench#json"
  get "template", to: "bench#template"
  get "db/item/:id", to: "bench#item"
  get "db/items", to: "bench#items"

  100.times do |n|
    get "api/v1/resource#{n}/:id", to: "bench#resource", defaults: { route: "resource#{n}" }
  end
end
