require "../../src/azu"
require "../../src/azu/http2"

# One small JSON endpoint over cleartext HTTP/2 and HTTP/1.1, for what `SERVER_THREADS` brings:
# `benchmark/driver/server_threads.py` runs it. HANDLERS picks the handlers: `default`, `nologger` (the default ones
# without Logger) or `none`.
module ServerThreadsBench
  struct Request
    include Azu::Request
  end

  struct User
    include Azu::Response

    def initialize(@id : Int64)
    end

    def render : String
      {id: @id, name: "Ada Lovelace"}.to_json
    end
  end

  struct UserEndpoint
    include Azu::Endpoint(Request, User)

    get "/users/:id"

    def call : User
      content_type "application/json"
      User.new(params["id"].to_i64)
    end
  end
end

app = Azu::App.default
app.config.host = "127.0.0.1"
app.config.http2.cleartext = true
case handlers = ENV.fetch("HANDLERS", "default")
when "default"  then app.start
when "nologger" then app.start(app.default_handlers.reject(Azu::Handler::Logger))
when "none"     then app.start([] of HTTP::Handler)
else                 abort "HANDLERS is default, nologger or none, not #{handlers}"
end
