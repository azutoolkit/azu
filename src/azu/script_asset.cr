require "digest/sha256"
require "http/server"

module Azu
  # :nodoc:
  #
  # Serves a script that ships inside the shard. With the matching `?v=` it is cacheable forever; without it the
  # browser has to revalidate through the ETag.
  class ScriptAsset
    include HTTP::Handler

    # *version* is a hash of the content.
    def initialize(@source : String, @version : String = Digest::SHA256.hexdigest(source)[0, 12])
      @etag = %("#{@version}")
    end

    def call(context : HTTP::Server::Context)
      response = context.response
      unless context.request.method.in?("GET", "HEAD")
        response.headers["Allow"] = "GET, HEAD"
        response.status = :method_not_allowed
        return
      end
      response.content_type = "application/javascript; charset=utf-8"
      response.headers["ETag"] = @etag
      response.headers["X-Content-Type-Options"] = "nosniff"
      response.headers["Cache-Control"] = context.request.query_params["v"]? == @version ? "public, max-age=31536000, immutable" : "no-cache"
      if fresh?(context.request.headers["If-None-Match"]?)
        response.status = :not_modified
      elsif context.request.method != "HEAD"
        response.print @source
      end
    end

    # Whether the client's `If-None-Match` (a list of tags, possibly weak) names the current script.
    private def fresh?(header : String?) : Bool
      return false unless header
      header.split(',').any? { |tag| (tag = tag.strip.lchop("W/")) == @etag || tag == "*" }
    end
  end
end
