# Azu on the http2 shard: the same four routes as the other servers, as endpoints.
#
#     app [CERTIFICATE KEY]
#
# AZU_STACK=default (the default handlers without the request logger), min (only Rescuer) or log (all of them);
# SERVER_THREADS=n; PORT=n to start several processes on one port (`port_reuse`). Prints its port.
ENV["CRYSTAL_ENV"] ||= "production"
require "azu"
require "azu/http2"

CHUNK   = Bytes.new(65_536, 'x'.ord.to_u8)
HEADERS = Array.new(30) { |i| {"X-Field-#{i}", "value #{i}"} }

struct NoRequest
  include Azu::Request
end

struct Text
  include Azu::Response

  def initialize(@body : String)
  end

  def render
    @body
  end
end

struct Many
  include Azu::Response

  def initialize(@size : Int64)
  end

  def render
  end

  def write_to(context : HTTP::Server::Context) : Nil
    left = @size
    context.response.content_length = left
    while left > 0
      chunk = CHUNK[0, Math.min(left, CHUNK.size)]
      context.response.write(chunk)
      left -= chunk.size
    end
  end
end

struct HelloEndpoint
  include Azu::Endpoint(NoRequest, Text)

  def call : Text
    content_type "text/plain"
    Text.new("Hello, World!")
  end
end

struct BytesEndpoint
  include Azu::Endpoint(NoRequest, Many)

  def call : Many
    Many.new(params["n"].to_i64)
  end
end

struct HeadersEndpoint
  include Azu::Endpoint(NoRequest, Text)

  def call : Text
    HEADERS.each { |name, value| header name, value }
    Text.new("ok")
  end
end

struct UploadEndpoint
  include Azu::Endpoint(NoRequest, Azu::Response::Empty)

  def call : Azu::Response::Empty
    context.request.body.try(&.skip_to_end)
    Azu::Response::Empty.new
  end
end

stack = ENV["AZU_STACK"]? || "default"
Log.setup(stack == "log" ? Log::Severity::Info : Log::Severity::Warn, Log::IOBackend.new(STDERR))

app = Azu::App.new
app.config.env = Azu::Environment::Production
app.config.host = "127.0.0.1"
app.config.port = ENV["PORT"]?.try(&.to_i) || 0
app.config.http2.cleartext = true
if certificate = ARGV[0]?
  app.config.ssl_cert = certificate
  app.config.ssl_key = ARGV[1]
end
app.routes do
  get "/", HelloEndpoint
  get "/bytes", BytesEndpoint
  get "/headers", HeadersEndpoint
  post "/upload", UploadEndpoint
end
handlers = case stack
           when "min" then [Azu::Handler::Rescuer.new] of HTTP::Handler
           when "log" then app.default_handlers
           else            app.default_handlers.reject(Azu::Handler::Logger)
           end
spawn do
  until address = app.address
    sleep 5.milliseconds
  end
  STDOUT.puts address.port
  STDOUT.flush
end
app.start(handlers)
