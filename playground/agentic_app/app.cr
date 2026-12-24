# Boots the expense approvals example: the web server and a runs worker in one process.
#
#     crystal run playground/agentic_app/app.cr   (needs Redis: REDIS_URL, or localhost:6379)
#
# It prints three tokens, once: the agent's (for /mcp and /api/), and the bearer tokens of ada (the person the
# agent works for) and bob (an approver). They are made at boot and live as long as the process: this is a
# playground, not a place to keep credentials.
require "./server"

# With a key the model sorts the expenses and the helper answers; without one keywords sort them and the helper says 503.
Expenses.model = nil if ENV["AI_API_KEY"]?.presence

ada = Azu::Auth::Identity.new("ada", permissions: ["expenses:submit"])
bob = Azu::Auth::Identity.new("bob", roles: ["approver"])
agent = Azu::Auth::Agent.new("expense-agent", permissions: ["expenses:submit"], delegator: ada)

agent_token = Azu::Auth::AgentToken.generate("exp_")
ada_token = Random::Secure.urlsafe_base64(24)
bob_token = Random::Secure.urlsafe_base64(24)

people = {ada_token => ada.as(Azu::Auth::Principal), bob_token => bob.as(Azu::Auth::Principal)}
app = Expenses.app(people)
app.config.host = ENV.fetch("HOST", "127.0.0.1")
app.config.port = ENV.fetch("PORT", "4000").to_i
handlers = Expenses.handlers(app, {Azu::Auth::AgentToken.digest(agent_token) => agent})

Azu::Runs.store = JoobQPro::Workflows::Store.new(JoobQ::RedisStore.instance.redis, namespace: "azuexpenses")
worker = Azu::Runs.worker(activity_workers: 2, orchestrators: 1, scheduler: true).start

puts "agent token (MCP at /mcp): #{agent_token}"
puts "ada (the agent's person):  #{ada_token}"
puts "bob (approver):            #{bob_token}"
puts "decide: curl -X POST -H 'Authorization: Bearer <bob>' -H 'Content-Type: application/json' " \
     "-d '{\"approve\":true}' http://#{app.config.host}:#{app.config.port}/expenses/1/decision"
puts "ask the helper: curl -X POST -H 'Authorization: Bearer <ada>' -H 'Content-Type: application/json' " \
     "-d '{\"text\":\"File my lunch, 12.50\"}' http://#{app.config.host}:#{app.config.port}/helper"

begin
  app.start(handlers)
ensure
  worker.stop
end
