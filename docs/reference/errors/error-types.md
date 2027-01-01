---
description: Azu's built-in error types, the status each one answers with, and the body it is written as.
---

# Error types

Every HTTP error Azu writes is an `Azu::Response::Error`: an `Exception` that is also an `Azu::Response`. Raise it
in an endpoint's `call` and the endpoint writes it to the client with its status (`Azu::Handler::Rescuer` does so for one
that a handler raises), in the format the `Accept`
header asks for. The classes come with `require "azu"`. This page lists them, their statuses and the body they are
written as; it does not cover exceptions that are not `Response::Error`s, which `Rescuer` answers with a `500`.

```crystal
error = Azu::Response::Error.new("Payment failed", HTTP::Status::BAD_REQUEST, ["card declined"])
error.status_code # => 400
error.title       # => "Payment failed"
```

## API

### Azu::Response::Error

**Properties:**
- `status : HTTP::Status` - HTTP status (`status_code` is the number)
- `title : String` - Short title
- `detail : String` - Longer explanation
- `code : String` - Stable machine-readable error code (for example `"unauthorized"`, `"forbidden"`, `"not_found"`, `"validation_failed"`)
- `details : JSON::Any?` - Optional structured payload emitted in `ErrorFormat::Envelope`
- `headers : HTTP::Headers` - Error-specific HTTP headers (`Allow`, `WWW-Authenticate`, `Retry-After`, `Upgrade`) applied when the error is written
- `source : String` - What the error is about, such as a path
- `errors : Array(String)` - Individual messages
- `context : ErrorContext?` - Additional context
- `error_id : String` - Unique id of this error, sent as `X-Error-ID`
- `fingerprint : String` - Stable hash of class, title, detail and source, sent as `X-Error-Fingerprint`
- `instance : String?` - The request path, set when the error is written

### BadRequest (400)

Invalid request from client. Also raised when a request body cannot be parsed into the request type.

```crystal
raise Azu::Response::BadRequest.new("Invalid JSON")
raise Azu::Response::BadRequest.new("Missing required field: email")
```

**Usage:** Malformed requests, invalid data formats

### AuthenticationError (401)

Authentication required. Sends `WWW-Authenticate: Bearer`; `www_authenticate:` changes the value, and `nil` leaves the
header out. `Unauthorized` is an alias.

```crystal
raise Azu::Response::AuthenticationError.new
raise Azu::Response::AuthenticationError.new("Invalid token")
```

**Usage:** Missing or invalid authentication

### AuthorizationError (403)

Access denied despite authentication.

```crystal
raise Azu::Response::AuthorizationError.new
raise Azu::Response::AuthorizationError.new("Admin access required")
```

**Usage:** Authenticated but not authorized

### Forbidden (403)

An `AuthorizationError` with a message of its own by default, "The server understood the request but refuses to
authorize it."

```crystal
raise Azu::Response::Forbidden.new
```

### NotFound (404)

Resource not found. The argument is the path, which is kept in `source`; `message:` replaces the detail.

```crystal
raise Azu::Response::NotFound.new("/users/123")
```

**Usage:** Resource doesn't exist. The router answers paths no route matches with it (it writes the error itself,
without raising it).

### MethodNotAllowed (405)

Method not allowed for the matched path; sets the `Allow` response header.

```crystal
raise Azu::Response::MethodNotAllowed.new("POST", "/users", ["GET", "HEAD"])
```

### TimeoutError (408)

```crystal
raise Azu::Response::TimeoutError.new("Upstream did not answer in time")
```

### Conflict (409)

Conflict with the current state of the target resource.

```crystal
raise Azu::Response::Conflict.new("Email already registered", code: "email_taken")
```

### PayloadTooLarge (413)

The request body is larger than the server accepts. Raised for bodies and uploads over the configured limits. The
answer carries `Connection: close`.

```crystal
raise Azu::Response::PayloadTooLarge.new
```

### UnsupportedMediaType (415)

The request `Content-Type` is not accepted by the endpoint or `config.hygiene.allowed_content_types`. Given `accept`,
a list of media types, the answer names them in `Accept` and `Accept-Post`.

```crystal
raise Azu::Response::UnsupportedMediaType.new("Content-Type must be application/json")
```

### UpgradeRequired (426)

Sets the `Upgrade` response header when `upgrade` is given.

```crystal
raise Azu::Response::UpgradeRequired.new("TLS/1.3 required", upgrade: "TLS/1.3")
```

### ValidationError (422)

Validation error with the failing fields (`UnprocessableEntity` is an alias). When a request breaks a validation rule
of its contract, the endpoint answers this `422` itself before `call` runs, so neither `Rescuer` nor the router is
involved and a handler that rescues `ValidationError` never sees it. Raise it yourself inside `call` for checks the
contract cannot express.

```crystal
raise Azu::Response::ValidationError.new({
  "email" => ["is invalid"],
  "name"  => ["is required"],
})

raise Azu::Response::ValidationError.new("email", "is invalid")
raise Azu::Response::ValidationError.new("The dates overlap") # no field
```

**Properties:**
- `field_errors : Hash(String, Array(String))`
- `add_field_error(field, message)` adds one more

**JSON Response** (an RFC 7807 problem document, sent as `application/problem+json` when the request's `Accept` names it and as `application/json` otherwise):

```json
{
  "type": "about:blank",
  "title": "Validation Error",
  "status": 422,
  "detail": "The request could not be processed due to validation errors.",
  "errors": {
    "email": ["is invalid"],
    "name": ["is required"]
  },
  "instance": "/users"
}
```

With `config.error_format = Azu::ErrorFormat::Legacy` the body is PascalCase (`FieldErrors`, `ErrorId`,
`Fingerprint`, ...).

### RateLimitError (429)

Rate limit exceeded (`TooManyRequests` is an alias). When `retry_after` (seconds) is given, the response carries a
`Retry-After` header.

```crystal
raise Azu::Response::RateLimitError.new
raise Azu::Response::RateLimitError.new(60)
```

**Usage:** Rate limiting

### DatabaseError (500)

```crystal
raise Azu::Response::DatabaseError.new
raise Azu::Response::DatabaseError.new("Database connection failed")
```

**Usage:** Failed database operations. Unhandled exceptions are turned into a generic 500 `Error` by `Rescuer`.

### ExternalServiceError (502)

A service this one depends on failed. The first argument is the service name.

```crystal
raise Azu::Response::ExternalServiceError.new("Payments", "Payment gateway error")
```

**Usage:** Proxy/gateway errors, failing third-party APIs

### ServiceUnavailable (503)

Temporary overload, maintenance, or upstream auth/audit store outage. Sets `Retry-After` when `retry_after` is given.

```crystal
raise Azu::Response::ServiceUnavailable.new("Try again shortly", retry_after: 5)
```

### Statuses without a dedicated class

For statuses without a dedicated subclass (such as 410, 501, or 504), build an `Azu::Response::Error` with the status, or define a
subclass (see [Creating Custom Errors](#creating-custom-errors)):

```crystal
raise Azu::Response::Error.new("Gone", HTTP::Status::GONE, ["Resource was permanently removed"])
```

Inside an endpoint, `error("Resource was permanently removed", 410)` builds the same object.

### ErrorContext

`Azu::ErrorContext` carries request details for debugging. Every field is optional.

```crystal
context = Azu::ErrorContext.new(request_id: "req-123", user_id: "42")
raise Azu::Response::Forbidden.new(context)
```

**Properties:** `timestamp`, `request_id`, `user_id`, `session_id`, `ip_address`, `user_agent`, `referer`,
`endpoint`, `method`, `params`, `headers` and `environment` (the redacted process environment, only when it was asked
for).

`ErrorContext.from_http_context(context, request_id)` fills the request fields from an `HTTP::Server::Context`.
Context is shown to clients only in the development environment, at `localhost` or an IP address
(see [Environments](../configuration/environments.md#what-depends-on-the-environment)).

### Creating custom errors

Subclass `Azu::Response::Error`, pass the title, status and messages to `super`, and set `detail` for the explanation:

```crystal
class InsufficientFundsError < Azu::Response::Error
  getter required : Float64
  getter available : Float64

  def initialize(@required : Float64, @available : Float64)
    super(
      title: "Insufficient Funds",
      status: HTTP::Status::UNPROCESSABLE_ENTITY,
      errors: [] of String
    )
    @detail = "Insufficient funds: need $#{@required}, have $#{@available}"
  end
end

class ConflictError < Azu::Response::Error
  def initialize(detail : String)
    super(title: "Conflict", status: HTTP::Status::CONFLICT, errors: [] of String)
    @detail = detail
  end
end

raise InsufficientFundsError.new(100.0, 25.0)
```

## Behavior

### Error response format

The endpoint (for an error raised in `call` and a broken contract), the router (for an unrouted path) and `Rescuer` (for
everything else) write an error in the format the first entry of the `Accept` header asks for: HTML (an error page),
JSON, XML or plain text. With no `Accept`, or `*/*`, the body is plain text (JSON with `error_format = Envelope`). The
JSON body is an RFC 7807 problem document, the same shape the `422` of a broken request contract uses, and it is the
same for every JSON client (see the `Content-Type` note below):

```json
{
  "type": "about:blank",
  "title": "Insufficient Funds",
  "status": 422,
  "detail": "Insufficient funds: need $100.0, have $25.0",
  "errors": [],
  "error_id": "4f2a...",
  "instance": "/transfers"
}
```

- `instance` is the request path (set when the error is written for a request) and never the error's own `source`.
- `title` is the error's own title, not always the status phrase; `status` and `detail` tell the rest.
- `Content-Type` is `application/problem+json` for a client whose `Accept` names it, `application/json` for any other JSON client (the body is the same).
- `errors` is a list of messages here; a `ValidationError` (and the contract `422`) puts an object of field name to
  messages there.
- `error_id` is the value of the `X-Error-ID` response header.
- In development `context`, `backtrace` and `exception` (the triage of the [exception
  page](../../how-to/errors/debug-exceptions.md#read-the-exception-page)) are added, except to a `ValidationError`.
  Production bodies never carry them.
- `error_format = Envelope` (also enabled by `config.api_defaults!`) writes a structured JSON envelope
  (`{"error":{"code":"...","message":"...","details":...,"request_id":"..."}}`) as `application/json`.
  `config.error_envelope.wrapper_key` customizes the outer key (`"error"` by default, or `nil` for a flat object),
  `config.validation_error_mode` selects `All` (the default) or `FirstMessageOnly`, and `config.error_renderer`
  replaces the renderer proc altogether.
- `error_format = Legacy` writes a PascalCase body (`Status`, `Link`, `Title`, `Detail`, `Source`, `Errors`,
  `ErrorId`, `Fingerprint`, `Context`, `Backtrace`, `Exception`, `Timestamp`) as `application/json`. That of a validation
  failure has `FieldErrors` in place of `Link`, `Source`, `Errors`, `Backtrace` and `Exception`.

### HTTP status codes summary

| Code | Name | Class |
|------|------|-------|
| 400 | Bad Request | `BadRequest` |
| 401 | Unauthorized | `AuthenticationError` |
| 403 | Forbidden | `AuthorizationError`, `Forbidden` |
| 404 | Not Found | `NotFound` |
| 405 | Method Not Allowed | `MethodNotAllowed` |
| 406 | Not Acceptable | `NotAcceptable` |
| 408 | Request Timeout | `TimeoutError` |
| 409 | Conflict | `Conflict` |
| 413 | Payload Too Large | `PayloadTooLarge` |
| 415 | Unsupported Media Type | `UnsupportedMediaType` |
| 422 | Unprocessable Entity | `ValidationError` |
| 426 | Upgrade Required | `UpgradeRequired` |
| 429 | Too Many Requests | `RateLimitError` |
| 500 | Internal Server Error | `Error`, `DatabaseError` |
| 502 | Bad Gateway | `ExternalServiceError` |
| 503 | Service Unavailable | `ServiceUnavailable` |

## See also

- [Handle errors gracefully](../../how-to/errors/handle-errors-gracefully.md)
- [Create custom errors](../../how-to/errors/create-custom-errors.md)
- [Built-in handlers: Rescuer](../handlers/built-in.md#handlerrescuer)
- [Response](../api/response.md)
