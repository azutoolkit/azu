---
description: "What Azu means by request, response and contract: a request and a response are structs, and the two an endpoint names are its contract."
---

# Requests, responses and contracts

A **request** is a struct that says what an endpoint accepts. A **response** is a struct that says what it returns. The
two together are the endpoint's **contract**: the promise it makes to whoever calls it.

So a request is not something different from a contract. It is the input half of one.

## One example

This endpoint creates a user. The first struct is the request, the second is the response, and the endpoint names
both:

<!-- prelude -->
```crystal
# The request: what goes in
struct CreateUserRequest
  include Azu::Request

  getter name : String
  getter email : String
  getter age : Int32? # Optional

  def initialize(@name = "", @email = "", @age = nil)
  end

  validate name, presence: true, size: 2..100
  validate email, presence: true, match: /@/
end

# The response: what comes out
struct UserResponse
  include Azu::Response

  def initialize(@id : Int64, @name : String)
  end

  def render
    {id: @id, name: @name}.to_json
  end
end

# The endpoint: its contract is the pair (CreateUserRequest, UserResponse)
struct CreateUserEndpoint
  include Azu::Endpoint(CreateUserRequest, UserResponse)

  post "/users"

  def call : UserResponse
    UserResponse.new(1_i64, create_user_request.name)
  end
end
```

You never build the request yourself. Azu builds it from what the client sent, checks it, and gives it to `call`
under the name of its type: `CreateUserRequest` becomes `create_user_request`.

## The words

| Word | What it is | In the example |
|---|---|---|
| **Request** | A struct with `include Azu::Request`: the fields an endpoint accepts and their rules | `CreateUserRequest` |
| **Rule** | A `validate` line in a request | `validate email, match: /@/` |
| **Response** | A struct with `include Azu::Response`: what the endpoint returns | `UserResponse` |
| **Contract** | The request and the response of an endpoint, taken together | `Endpoint(CreateUserRequest, UserResponse)` |

These docs also say **request contract** and **response contract**. They are longer names for the same two structs: a
"request contract" is a request.

Two more things have similar names:

- **The HTTP request** is the raw message from the client: method, path, headers, body. It is Crystal's
  `HTTP::Request`, and an endpoint reads it as `context.request`. An Azu request is the typed struct made from it.
- **A runtime contract** is a separate, optional feature, `Azu::Contract`. It states what one of *your methods*
  promises. [Runtime contracts are something else](#runtime-contracts-are-something-else) compares the two.

## What happens to a call

```mermaid
flowchart TB
    client["Client sends POST /users"] --> build{"Do the values fit the field types?"}
    build -->|"no"| bad["400: call does not run"]
    build -->|"yes"| rules{"Do the validate rules hold?"}
    rules -->|"no"| invalid["422 with the failing fields: call does not run"]
    rules -->|"yes"| call["call runs with create_user_request"]
    run --> response["UserResponse is rendered and sent"]
```

The same example with four bodies sent to `POST /users`:

| The client sends | Azu answers | Why |
|---|---|---|
| `{"name": "Ada", "email": "ada@example.com"}` | `200` | It fits the types and the rules |
| `{"name": "A", "email": "ada@example.com"}` | `422` | The types fit, but `name` breaks `size: 2..100` |
| `{"name": "Ada", "email": "ada@example.com", "age": "old"}` | `400` | `"old"` is not an `Int32` |
| `{"name": "Ada"}` | `400` | `email` is not optional and is missing |

The response half is checked earlier, by the compiler: a `call` that returns anything but a `UserResponse` does not
build.

## Runtime contracts are something else

`Azu::Contract` borrows the word for a different job. A request checks what a *client* sends. A runtime contract checks
what *your own code* does, method by method, with `expects`, `ensures` and `invariant`.

| | Request and response | Runtime contract |
|---|---|---|
| You write | `include Azu::Request`, `include Azu::Response` | `include Azu::Contract` |
| It describes | What an endpoint accepts and returns | What a method needs and guarantees |
| It guards against | Bad input from outside | A bug in the program |
| When it breaks | `400` or `422`: the client must fix the call | `500`: you must fix the code |
| Do you need it? | Yes, for an endpoint that takes input | No, it is opt-in: `require "azu/contract"` |

Learn requests and responses first. Every endpoint uses them. Add runtime contracts later, where a mistake is costly:
[Guard behavior with contracts](../../how-to/testing/guard-behavior-with-contracts.md).

The rest of this page is about requests and responses only.

## The contract pattern

### Traditional approach

In many frameworks, request handling is implicit. In a Rails controller the shape of the input is spread over the
file:

```ruby
# Rails controller
def create
  @user = User.new(user_params)
  # What is user_params? What fields are allowed?
  # What validations apply? What if name is missing?
end

private

def user_params
  params.require(:user).permit(:name, :email, :age)
  # Scattered across the file
  # Not type-safe
  # Validation elsewhere
end
```

The input shape is not written down in one place, validation is separate from the definition, nothing is checked at
compile time, and a field is easy to miss.

### Contract approach

In Azu the input has a type of its own: the request. `CreateUserRequest` above answers every question the controller
leaves open:

| Question | Where the request answers it |
|---|---|
| Which fields are allowed? | The `getter` lines |
| What type is each one? | `String`, `Int32?` |
| Which may be left out? | The ones whose type ends in `?`, or that have a default on the `getter` line |
| What must be true of the values? | The `validate` lines |

The endpoint then names the request and the response, and that line is its contract:
`include Azu::Endpoint(CreateUserRequest, UserResponse)`.

## The request in detail

### Parts

1. **Fields**: the `getter` lines, filled from what the client sent
2. **Types**: Crystal types (`String`, `Int32`, and so on)
3. **Optional fields**: a type that ends in `?`
4. **Rules**: the `validate` lines, checked before `call` runs

The `initialize` with defaults is there for you, not for the client: it lets a spec build a request by hand.

### Where the values come from

Azu builds a request from:
- JSON bodies (`application/json`)
- Form data (`application/x-www-form-urlencoded`) and the query string

Uploaded files of multipart forms are read from `params.files` in the endpoint rather than from the request.

## The response in detail

A response is any struct that includes `Azu::Response` and has a `render` method, as `UserResponse` does.

### Parts

1. **Constructor** - Accepts data to render
2. **Render method** - Produces output string
3. **Content type** - Implicit or explicit

### Return type enforcement

The compiler ensures you return the declared type. This endpoint does not compile, which is the point:

<!-- skip -->
```crystal
struct MyEndpoint
  include Azu::Endpoint(Azu::Request, UserResponse)

  get "/mine"

  def call : UserResponse
    # Must return UserResponse
    "string" # Compile error!
  end
end
```

## What you gain

### 1. Self-documentation

A request documents the input of the API:

```crystal
struct SearchRequest
  include Azu::Request

  getter query : String         # Search term
  getter page : Int32 = 1       # Page number
  getter per_page : Int32 = 20  # Results per page
  getter sort : String = "date" # Sort field

  def initialize(@query = "")
  end
end
```

Reading the request tells you exactly what the API accepts, and reading the response tells you what it returns. The
endpoint names both: `include Azu::Endpoint(CreateUserRequest, UserResponse)` is enough for a new developer to see
what goes in and what comes out.

### 2. Validation

Validations run before your code, and they live with the fields they check, so there is no hunting through other
files:

<!-- prelude -->
```crystal
struct OrderItem
  include JSON::Serializable
  include URI::Params::Serializable

  property product_id : Int64
  property quantity : Int32
end

struct CreateOrderRequest
  include Azu::Request

  getter items : Array(OrderItem)
  getter shipping_address : String
  getter payment_method : String

  def initialize(@items = [] of OrderItem, @shipping_address = "", @payment_method = "")
  end

  validate items, presence: true, message: "must have at least one item"
  validate shipping_address, presence: true
  validate payment_method, in: %w(card paypal bank)
end
```

Invalid requests never reach `call`: the endpoint answers `422` itself, with the failing fields
(see [Handle Validation Errors](../../how-to/validation/handle-validation-errors.md)).

### 3. Type safety

Types are enforced at compile time:

```crystal
struct AgeRequest
  include Azu::Request

  getter age : Int32?

  def initialize(@age = nil)
  end
end

struct AgeEndpoint
  include Azu::Endpoint(AgeRequest, Azu::Response::Empty)

  post "/age"

  def call : Azu::Response::Empty
    # age is Int32?, not String
    if age = age_request.age
      check_age(age) # Compiler knows it's Int32
    end
    Azu::Response::Empty.new
  end

  private def check_age(age : Int32) : Bool
    age >= 18
  end
end
```

### 4. Refactoring confidence

Changing a request or a response triggers compile errors:

<!-- skip -->
```crystal
# Before
struct UserResponse
  include Azu::Response

  def initialize(@id : Int64, @name : String)
  end
end

# After - add required field
struct UserResponse
  include Azu::Response

  def initialize(@id : Int64, @name : String, @permissions : Array(String))
  end
end

# All usages that don't provide permissions will fail to compile
```

### 5. Testing

A request needs no server to test: construct it and ask `valid?` and `errors`.

```crystal
require "spec"

describe CreateUserRequest do
  it "validates presence of name" do
    request = CreateUserRequest.new(name: "", email: "a@b.com")
    request.valid?.should be_false
    request.errors.map(&.field).should contain(:name)
  end

  it "validates email format" do
    request = CreateUserRequest.new(name: "Alice", email: "invalid")
    request.valid?.should be_false
  end
end
```

## Endpoints without input or output

An endpoint that reads nothing but its route parameters names the bare `Azu::Request`:

```crystal
struct GetUserEndpoint
  include Azu::Endpoint(Azu::Request, UserResponse)

  get "/users/:id"

  def call : UserResponse
    # No request body to parse
    # Use params for route parameters
    id = params["id"].to_i64? || raise Azu::Response::NotFound.new("/users/#{params["id"]}")
    UserResponse.new(id, "Ada")
  end
end
```

An endpoint that returns no body names `Azu::Response::Empty`:

```crystal
struct DeleteUserEndpoint
  include Azu::Endpoint(Azu::Request, Azu::Response::Empty)

  delete "/users/:id"

  def call : Azu::Response::Empty
    # delete the user here
    status 204
    Azu::Response::Empty.new
  end
end
```

## Composition

A request can hold other types, as `CreateOrderRequest` does with `Array(OrderItem)`. A nested type includes
both `JSON::Serializable` and `URI::Params::Serializable`, because a request is built from JSON and from form input,
and an endpoint that uses it does not compile without both.

The endpoint reads the nested values with their types, with no casting, no string parsing and no `nil` surprises:

```crystal
struct OrderResponse
  include Azu::Response

  def initialize(@units : Int32)
  end

  def render
    {units: @units}.to_json
  end
end

struct CreateOrderEndpoint
  include Azu::Endpoint(CreateOrderRequest, OrderResponse)

  post "/orders"

  def call : OrderResponse
    # Type is known: Array(OrderItem)
    items = create_order_request.items

    units = 0
    items.each do |item|
      # Type is known: OrderItem
      units += item.quantity
    end

    OrderResponse.new(units)
  end
end
```

## Versioning an API

Write separate requests and responses for each version, and let each version's endpoints use their own:

```crystal
module V1
  struct UserResponse
    include Azu::Response

    def initialize(@name : String)
    end

    # V1 format
    def render
      {name: @name}.to_json
    end
  end
end

module V2
  struct UserResponse
    include Azu::Response

    def initialize(@name : String, @email : String)
    end

    # V2 format with additional fields
    def render
      {name: @name, email: @email}.to_json
    end
  end
end

struct V1::UsersEndpoint
  include Azu::Endpoint(Azu::Request, V1::UserResponse)

  get "/v1/users"

  def call : V1::UserResponse
    V1::UserResponse.new("Ada")
  end
end

struct V2::UsersEndpoint
  include Azu::Endpoint(Azu::Request, V2::UserResponse)

  get "/v2/users"

  def call : V2::UserResponse
    V2::UserResponse.new("Ada", "ada@example.com")
  end
end
```

## Tooling reads contracts

Because the shape of the input and output is declared in types, tooling can read it. Azu itself builds an OpenAPI 3.1
document from the `Endpoint(Request, Response)` contracts of an app with `Azu::OpenAPI.document`, and
`Azu::OpenAPI::Handler` serves it (see [OpenAPI](../../reference/api/openapi.md)). The Azu CLI exports a
specification from a project with `azu openapi:export`, and can generate code from a specification with
`azu openapi:generate`.

## Trade-offs

### More boilerplate

Every endpoint that takes input needs a struct of its own: the fields, an `initialize` with defaults and the rules,
as `CreateUserRequest` shows.

### Rigid structure

Dynamic patterns are harder:

```ruby
# Ruby: Accept any fields
params.permit!
```

A request must define all its fields. `JSON::Any` holds data that is truly dynamic:

```crystal
struct FlexibleRequest
  include Azu::Request

  getter name : String
  getter settings : Hash(String, JSON::Any)

  def initialize(@name = "", @settings = {} of String => JSON::Any)
  end
end
```

### Comparison

| Aspect | Implicit (params) | Explicit (request structs) |
|--------|------------------|---------------------|
| Discoverability | Low | High |
| Type safety | None | Full |
| Validation | Scattered | Colocated |
| Documentation | Manual | From the types |
| Testing | Complex | Simple |
| Refactoring | Risky | Safe |

## Why Azu uses contracts

Contracts follow from Azu's goals: explicit code over implicit conventions, errors found at compile time rather than
at runtime, documentation that is the code itself (types do not go out of date), and code that is easy to verify,
since a request can be tested on its own.

## Best practices

1. **One request per use case**
   ```text
   struct CreateUserRequest    # For creation
   struct UpdateUserRequest    # For updates (might have optional fields)
   ```

2. **Use meaningful names**
   ```text
   struct SearchProductsRequest  # Clear purpose
   struct ProductListResponse    # Clear output
   ```

3. **Keep responses focused**
   ```text
   # Good: focused response
   struct UserResponse
     def initialize(@user : User)
     end
   end

   # Avoid: kitchen-sink response
   struct BigResponse
     def initialize(@user, @posts, @comments, @notifications, ...)
     end
   end
   ```

## See also

- [Endpoints](endpoints.md)
- [Type safety](../architecture/type-safety.md)
- [Request](../../reference/api/request.md)
- [Response](../../reference/api/response.md)
- [Validate requests](../../how-to/validation/validate-requests.md)
- [Runtime contracts](../../reference/api/contracts.md): `Azu::Contract`, for the promises of your own methods
