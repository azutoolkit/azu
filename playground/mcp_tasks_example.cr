# An MCP task that survives its worker: an agent calls a confirm: true tool as a task, the worker stops while the
# task waits for a person, a new worker picks it up after the approval, and the agent reads the result.
#
#     crystal run playground/mcp_tasks_example.cr   (needs Redis: REDIS_URL, or localhost:6379)
require "../src/azu"
require "../src/azu/mcp/mcp"
require "../src/azu/mcp/tasks"

struct PublishRequest
  include Azu::Request

  getter title : String

  def initialize(@title = "")
  end
end

struct Published
  include Azu::Response
  include JSON::Serializable

  getter title : String
  getter by : String

  def initialize(@title : String, @by : String)
  end

  def render
    to_json
  end
end

struct PublishEndpoint
  include Azu::Endpoint(PublishRequest, Published)

  require_permissions :posts_write
  mcp_tool "publish", task: true, confirm: true

  def call : Published
    content_type "application/json"
    Published.new(publish_request.title, principal!.id)
  end
end

app = Azu::App.new
app.config.auth.enabled = true
app.routes { post "/publish", PublishEndpoint, public: false }

Azu::Runs.store = JoobQPro::Workflows::Store.new(JoobQ::RedisStore.instance.redis, namespace: "azuplayground")
Azu::MCP::Tasks.app = app
server = Azu::MCP::Server.new(app, Azu::MCP::Info.new("blog", "1.0.0"), Azu::MCP::Catalog.new(app))
agent = Azu::Auth::Agent.new("agent-1", permissions: ["posts_write"], delegator: Azu::Auth::Identity.new("ada"))

rpc = ->(method : String, params : String) {
  context = HTTP::Server::Context.new(HTTP::Request.new("POST", "/mcp"), HTTP::Server::Response.new(IO::Memory.new))
  context.principal = agent
  message = JSON.parse(%({"jsonrpc":"2.0","id":1,"method":"#{method}","params":#{params}}))
  JSON.parse(Azu::OpenAPI.encode(server.handle(message, context).not_nil!))
}

task = rpc.call("tools/call", %({"name":"publish","arguments":{"title":"Hello"},"task":{}}))["result"]["task"]
id = task["taskId"].as_s
puts "task #{id}: #{task["status"]}"

worker = Azu::Runs.worker(activity_workers: 1, orchestrators: 1, scheduler: false)
worker.start
until rpc.call("tasks/get", %({"taskId":"#{id}"}))["result"]["statusMessage"]? == "waiting for a person's approval"
  sleep 50.milliseconds
end
puts "waiting for a person's approval; stopping the worker"
worker.stop

Azu::Runs.approve(id, "confirm", principal: Azu::Auth::Identity.new("bob"))
worker = Azu::Runs.worker(activity_workers: 1, orchestrators: 1, scheduler: false)
worker.start
result = rpc.call("tasks/result", %({"taskId":"#{id}"}))["result"]
worker.stop
puts "#{rpc.call("tasks/get", %({"taskId":"#{id}"}))["result"]["status"]}: #{result["structuredContent"].to_json}"
