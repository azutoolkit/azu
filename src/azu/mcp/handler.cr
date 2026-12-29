require "http/server/handler"

module Azu::MCP
  # Serves the app's tools over MCP's Streamable HTTP transport at `path` (POST, JSON responses, no SSE stream and
  # no session). Put it in the chain after authentication, so the caller of a tool is the principal of the request:
  #
  # ```
  # require "azu/mcp"
  #
  # app.start([
  #   Azu::MCP::Handler.new(app, info: Azu::MCP::Info.new("shop", "1.0.0")),
  # ] of HTTP::Handler, defaults: true)
  # ```
  #
  # Clients of protocol 2026-07-28, which name themselves on every request, and clients that begin with `initialize` use
  # the same path; each request is answered in the protocol it is written in.
  #
  # A request from a browser page on another origin is refused: its `Origin` must be the host the request was sent to, or
  # one listed in `allowed_origins`. When no principal is authenticated, that host must be an IP address or `localhost`:
  # any site can point its own domain name here (DNS rebinding), so list the app's name to let its pages in. The catalog is built by the first request and kept.
  class Handler
    include HTTP::Handler

    # The largest message read; a larger one is refused with 413.
    MAX_BODY = 1_048_576

    def initialize(
      @app : App,
      *,
      @info : Info,
      path : String = "/mcp",
      @allowed_origins : Array(String) = [] of String,
      @instructions : String? = nil,
      @approval : Approval? = nil,
      @on_initialize : OnInitialize? = nil,
      @task_settings : TaskSettings = TaskSettings.new,
      @on_client : OnClient? = nil,
      @list_ttl : Time::Span = 5.minutes,
      @client_confirm : ClientConfirm? = nil,
    )
      if @approval && @client_confirm
        raise ArgumentError.new("Give approval or client_confirm, not both: the client's answer never replaces the app's approval")
      end
      raise ArgumentError.new("list_ttl must not be negative") if @list_ttl.negative?
      @path = path.rstrip('/')
      @path = "/" if @path.empty?
      @lock = Mutex.new
      @server = nil.as(Server?)
    end

    def call(context : HTTP::Server::Context)
      request = context.request
      path = request.path.rstrip('/')
      return call_next(context) unless (path.empty? ? "/" : path) == @path

      return refuse(context, 403, "This origin may not use the MCP server") unless origin_allowed?(context)
      unless request.method == "POST"
        context.response.headers["Allow"] = "POST"
        return refuse(context, 405, "Send MCP messages with POST; this server opens no event stream")
      end
      unless request.headers["Content-Type"]?.try(&.downcase.starts_with?("application/json"))
        return refuse(context, 415, "MCP messages are application/json")
      end

      serve(context)
    end

    private def serve(context : HTTP::Server::Context) : Nil
      body = read_body(context.request)
      return refuse(context, 413, "The message is larger than #{MAX_BODY} bytes") unless body
      message = begin
        JSON.parse(body)
      rescue JSON::ParseException
        return answer(context, 400, server.failure(nil, Server::PARSE_ERROR, "The body is not JSON"))
      end
      if (object = message.as_h?) && Envelope.modern?(object, context.request.headers)
        status, answered = server.handle_modern(object, context)
        return answered ? answer(context, status, answered) : (context.response.status_code = status)
      end
      if reply = server.handle(message, context)
        answer(context, reply.has_key?("error") && reply["id"]?.nil? ? 400 : 200, reply)
      else
        context.response.status_code = 202
      end
    end

    private def read_body(request : HTTP::Request) : String?
      return "" unless io = request.body
      buffer = IO::Memory.new
      copied = IO.copy(io, buffer, MAX_BODY + 1)
      copied > MAX_BODY ? nil : buffer.to_s
    end

    private def origin_allowed?(context : HTTP::Server::Context) : Bool
      Auth::Origin.allowed?(context.request, @allowed_origins, any_host: !context.principal?.nil?)
    end

    private def refuse(context : HTTP::Server::Context, status : Int32, message : String) : Nil
      answer(context, status, server.failure(nil, Server::INVALID_REQUEST, message))
    end

    private def answer(context : HTTP::Server::Context, status : Int32, reply : OpenAPI::Map) : Nil
      response = context.response
      response.status_code = status
      response.content_type = "application/json"
      response.headers["Cache-Control"] = "no-store"
      body = OpenAPI.encode(reply)
      response.content_length = body.bytesize
      response << body
    end

    private def server : Server
      @lock.synchronize do
        @server ||= begin
          tasks = MCP.tasks
          tasks.try(&.attach(@app))
          Server.new(@app, @info, Catalog.new(@app), @instructions, @approval, @on_initialize, tasks, @task_settings,
            @on_client, @list_ttl, @client_confirm)
        end
      end
    end
  end
end
