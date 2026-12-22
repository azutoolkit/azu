require "azu"
require "azu/mcp"

struct CreatePostRequest
  include Azu::Request

  getter title : String

  validate title, presence: true, size: 3..80

  def initialize(@title = "")
  end
end

struct CreatePostEndpoint
  include Azu::Endpoint(CreatePostRequest, PostResponse)

  post "/posts"
  description "Publish a blog post"
  mcp_tool "create_post", idempotent: false

  def call : PostResponse
    content_type "application/json"
    PostResponse.new(create_post_request.title)
  end
end
