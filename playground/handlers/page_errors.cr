require "../../src/azu"

module ExampleApp
  # Turns errors into a friendly HTML page when the client asks for HTML. API clients
  # (any other Accept header) still get the framework's JSON/text error, and in development
  # unexpected exceptions still reach the debug page.
  class PageErrors
    include HTTP::Handler

    HEADLINES = {
      400 => "That request didn't look right",
      401 => "Please sign in first",
      403 => "You can't open that",
      404 => "We couldn't find that page",
      422 => "Some details need another look",
      429 => "Slow down a little",
      500 => "Something broke on our side",
      502 => "A partner service is having a moment",
      504 => "That took too long",
    }

    GENERIC_DETAIL = "An unexpected error occurred. It has been logged."

    # The router writes its own page for an unknown path, and a page that has been written cannot be taken back: one
    # larger than the response's buffer is partly sent already. So the router is told to raise instead, and the 404
    # is answered like any other error below.
    def initialize(router : Azu::Router = Azu::CONFIG.router)
      router.not_found = ->(context : HTTP::Server::Context) : Nil { raise Azu::Response::NotFound.new(context.request.path) }
    end

    def call(context : HTTP::Server::Context)
      call_next(context)
    rescue ex : Azu::Response::Error
      raise ex unless wants_html?(context)
      # What went wrong inside the server is for the log, not for the visitor.
      Log.error(exception: ex) { "#{ex.status_code} #{ex.title}" } if ex.status_code >= 500
      render(context, ex.status_code, detail(context, ex), ex.errors)
    rescue ex : HTTP::Server::ClientError
      raise ex
    rescue ex : Exception
      raise ex if Azu::CONFIG.env.development? || !wants_html?(context)
      Log.error(exception: ex) { "Unhandled error serving #{context.request.method} #{context.request.path}" }
      render(context, 500, GENERIC_DETAIL, [] of String)
    end

    private def detail(context : HTTP::Server::Context, ex : Azu::Response::Error) : String
      return GENERIC_DETAIL if ex.status_code >= 500
      return ex.detail unless ex.is_a?(Azu::Response::NotFound)
      "Nothing lives at #{context.request.path}. It may have moved, or the link may be mistyped."
    end

    private def wants_html?(context : HTTP::Server::Context) : Bool
      context.request.headers["Accept"]?.try(&.includes?("text/html")) || false
    end

    private def render(context : HTTP::Server::Context, code : Int32, detail : String, errors : Array(String)) : Nil
      context.response.status_code = code
      context.response.content_type = "text/html"
      headline = HEADLINES[code]? || HTTP::Status.new(code).description || "Something went wrong"
      kind = code >= 500 ? "bad" : (code == 404 ? "info" : "warn")
      context.response.print Page.new(
        "error_page.html", context, "errors",
        code: code, headline: headline, detail: detail, errors: errors, kind: kind,
        request_id: context.request.headers["X-Request-ID"]?
      ).render
    end
  end
end
