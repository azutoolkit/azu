struct PublishEndpoint
  include Azu::Endpoint(PublishRequest, Published)

  post "/posts"
  description "Publish a blog post"
  require_scopes "posts:write"
  mcp_tool "publish_post", idempotent: false

  def call : Published
    content_type "application/json"
    Published.new(publish_request.title, principal!.id)
  end
end

handlers = [
  Azu::Handler::Rescuer.new,
  Azu::Handler::Authentication.new(app.config),
  Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("blog", "1.0.0")),
] of HTTP::Handler
