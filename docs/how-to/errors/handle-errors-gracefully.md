---
description: Catch, format, log and report errors in your Azu application.
---

# Handle errors gracefully

## Built-in error handling

An `Azu::Response::Error` raised in an endpoint's `call` is answered by the endpoint itself, with the error's own status.
The Rescuer handler catches the rest: it turns any other exception into a `500`, and renders an `Azu::Response::Error`
that another handler raised. Both write the format the `Accept` header asks for (HTML, JSON, XML or plain text).
`start` without arguments already includes `Rescuer`:

```crystal
module MyApp
  include Azu
end

MyApp.start # the default stack: RequestId, Logger, Rescuer, ...
```

## HTTP error responses

Use built-in error responses:

```crystal
struct UserResponse
  include Azu::Response

  def render
    "user"
  end
end

struct ShowUserEndpoint
  include Azu::Endpoint(Azu::Request, UserResponse)

  get "/users/:id"

  def call : UserResponse
    unless params["id"] == "1"
      raise Azu::Response::NotFound.new("/users/#{params["id"]}")
    end

    UserResponse.new
  end
end
```

Available error responses:
- `Azu::Response::BadRequest` (400)
- `Azu::Response::AuthenticationError` (401)
- `Azu::Response::AuthorizationError` and `Azu::Response::Forbidden` (403)
- `Azu::Response::NotFound` (404)
- `Azu::Response::ValidationError` (422)
- `Azu::Response::RateLimitError` (429)
- `Azu::Response::Error` (500 unless you give a status)

See the [Error Types Reference](../../reference/errors/error-types.md) for all of them, and for statuses that have no class
of their own.

## Custom error handler

To answer `Azu::Response::Error`s in your own format, set `config.error_renderer`. It writes the body of the errors
raised in `call`, of a request that breaks its contract (`400`, `422`), of the router's `404` and of what `Rescuer`
answers. The status is set before it runs:

```crystal
Azu::CONFIG.error_renderer = ->(context : HTTP::Server::Context, error : Azu::Response::Error) do
  context.response.content_type = "application/json"
  context.response.print({error: error.detail, details: error.errors}.to_json)
end
```

With it, `raise Azu::Response::NotFound.new("/users/2")` answers `404` with
`{"error":"The server can't find the requested resource.","details":[]}`.

To decide the status of other exceptions too, create a handler. A handler is an `HTTP::Handler`: it calls `call_next` and
rescues what the rest of the chain raises. Put it after `Rescuer` to see exceptions first, or instead of it.

A handler never sees an `Azu::Response::Error` raised in `call`, nor a request that breaks its contract: the endpoint
answers both, and the handler sees only the final status code on the way out. The `Azu::Response::Error` branch below is
for the handlers after this one, and the `JSON::ParseException` and `KeyError` branches are for code in `call` that
parses JSON or reads `params["name"]` itself:

```crystal
class ErrorHandler
  include HTTP::Handler

  Log = ::Log.for(self)

  def call(context : HTTP::Server::Context)
    call_next(context)
  rescue ex : Azu::Response::Error
    respond_with_error(context, ex.status_code, ex.detail, ex.errors)
  rescue ex : JSON::ParseException
    respond_with_error(context, 400, "Invalid JSON: #{ex.message}")
  rescue ex : KeyError
    respond_with_error(context, 400, ex.message || "Missing parameter")
  rescue ex
    handle_unknown_error(context, ex)
  end

  private def handle_unknown_error(context : HTTP::Server::Context, ex : Exception)
    Log.error(exception: ex) { "Unhandled error" }

    if Azu.current_config.env.production?
      respond_with_error(context, 500, "Internal server error")
    else
      respond_with_error(context, 500, ex.message || "Error", ex.backtrace)
    end
  end

  private def respond_with_error(context : HTTP::Server::Context, status : Int32, message : String, details : Array(String) = [] of String)
    context.response.status_code = status
    context.response.content_type = "application/json"

    body = {error: message, details: details}

    context.response.print(body.to_json)
  end
end
```

## Endpoint-level error handling

Handle errors within endpoints:

```crystal
class InsufficientInventoryError < Exception
end

class PaymentDeclinedError < Exception
end

struct ErrorResponse
  include Azu::Response

  def initialize(@message : String)
  end

  def render
    {error: @message}.to_json
  end
end

struct OrderResponse
  include Azu::Response

  def render
    {status: "created"}.to_json
  end
end

struct CreateOrderEndpoint
  include Azu::Endpoint(Azu::Request, OrderResponse | ErrorResponse)

  post "/orders"

  def call : OrderResponse | ErrorResponse
    validate_inventory
    create_order

    status 201
    OrderResponse.new
  rescue ex : InsufficientInventoryError
    status 422
    ErrorResponse.new("Insufficient inventory: #{ex.message}")
  rescue ex : PaymentDeclinedError
    status 402
    ErrorResponse.new("Payment declined: #{ex.message}")
  end

  private def validate_inventory
    # Check inventory...
  end

  private def create_order
    # Create order...
  end
end
```

When an endpoint can answer with more than one response type, declare the union as its response type, as above.
For failures, raising an `Azu::Response::Error` subclass is usually simpler: the status and body come from the error.

## Error response format

Create a consistent error response:

```crystal
struct ApiErrorResponse
  include Azu::Response

  def initialize(
    @message : String,
    @code : String? = nil,
    @details : Hash(String, String)? = nil,
  )
  end

  def render
    error = {} of String => (String | Hash(String, String))
    error["message"] = @message
    error["code"] = @code.not_nil! if @code
    error["details"] = @details.not_nil! if @details

    {error: error}.to_json
  end
end
```

## Logging errors

Log errors with context:

```crystal
class ErrorLogger
  include HTTP::Handler

  Log = ::Log.for(self)

  def call(context : HTTP::Server::Context)
    call_next(context)
  rescue ex
    log_error(context, ex)
    raise ex
  end

  private def log_error(context : HTTP::Server::Context, ex : Exception)
    Log.error(exception: ex) {
      {
        error_class: ex.class.name,
        message:     ex.message,
        path:        context.request.path,
        method:      context.request.method,
        request_id:  context.request.headers["X-Request-ID"]?,
        user_agent:  context.request.headers["User-Agent"]?,
      }.to_json
    }
  end
end
```

Put it after `Rescuer` in the handler list so it sees the exception before `Rescuer` turns it into a response. An
`Azu::Response::Error` raised in `call` does not pass through it, not even a `500` such as `DatabaseError`: the endpoint
answers it without an error line in the log. Log it where you raise it.

## Error monitoring

Send unexpected exceptions to external monitoring (an `Azu::Response::Error` raised in `call` does not reach a
handler). The `ExternalTracker` module below stands in for your tracker's SDK (Sentry, Honeybadger, ...):

```crystal
module ExternalTracker
  def self.capture(ex : Exception, extra : Hash(String, String)) : Nil
  end
end

class ErrorReporter
  include HTTP::Handler

  def call(context : HTTP::Server::Context)
    call_next(context)
  rescue ex
    report_error(context, ex)
    raise ex
  end

  private def report_error(context : HTTP::Server::Context, ex : Exception)
    return unless Azu.current_config.env.production?

    ExternalTracker.capture(ex, {
      "path"   => context.request.path,
      "method" => context.request.method,
    })
  end
end
```

## See also

- [Create Custom Errors](create-custom-errors.md)
