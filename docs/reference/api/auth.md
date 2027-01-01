---
description: "`Azu::Auth`, `Azu::Access`, `Azu::RouteOptions`, and `Azu::Handler::Authentication`: principals, authenticators, role hierarchies, permissions, OAuth 2.0 scopes, and check-order guarantees."
---

# Authentication and authorization

`Azu::Auth`, `Azu::Access`, and `Azu::Handler::Authentication` authenticate callers before routing and authorize them against per-route role, permission, and OAuth 2.0 scope rules after routing. They are part of `require "azu"`. Authentication runs before the segment tree matches a path, so an unauthenticated request gets `401` without revealing which paths or methods exist; authorization runs as a post-match router hook after `404` and `405` and before the endpoint action.

<!-- prelude -->
```crystal
require "azu"

struct SecretEndpoint
  include Azu::Endpoint(Azu::Request, Azu::Response::Empty)

  get "/secrets"
  require_role :operator
  require_scopes "secrets:read"

  def call : Azu::Response::Empty
    Azu::Response::Empty.new
  end
end
```

```crystal
app = Azu::App.new
app.config.api_defaults!
app.config.auth.jwt Azu::Env.secret("JWT_SECRET"),
  issuer: "https://auth.example.com",
  audience: "https://api.example.com"
app.config.auth.role_hierarchy :viewer, :operator, :admin

app.routes do
  endpoint SecretEndpoint
end
```

## API

### Principals (`Azu::Auth::Principal` and `Azu::Auth::Identity`)

`Azu::Auth::Principal` is an abstract reference class stored on `HTTP::Server::Context#principal`. `Azu::Auth::Identity` is the built-in concrete subclass.

| Method | Returns | Notes |
|---|---|---|
| `Principal#id` | `String` | Subject identifier (`sub` claim in JWT / Authly tokens) |
| `Principal#name` | `String?` | Optional display name (`name` or `preferred_username` claim) |
| `Principal#roles` | `Enumerable(String)` | Granted role names |
| `Principal#permissions`, `Principal#scopes` | `Enumerable(String)` | Granted permissions / OAuth 2.0 scopes |
| `Principal#claims` | `Hash(String, JSON::Any)` | Verified token claims (`{}` when none) |
| `Principal#auth_scheme` | `Symbol` | `:bearer`, `:jwt`, `:dpop`, `:agent`, `:cookie`, etc. Used by `Handler::CSRF` to exempt non-cookie credentials |
| `Principal#enrolment_pending?` | `Bool` | When `true`, refuses routes that are not `enrolment_exempt: true` or `public: true` with `403` |
| `Principal#valid?(context)` | `Bool` | Per-request validity hook; returning `false` answers `401` |
| `Principal#has_role?(role)` | `Bool` | Exact role membership check |
| `Principal#has_permission?(perm)`, `Principal#has_scope?(scope)` | `Bool` | Exact permission / scope membership check |
| `Principal#mfa_verified?` | `Bool` | `true` when multi-factor authentication has been verified (an `mfa`, `mfa_verified` or `challenge_verified` claim, `amr` containing one of `Identity::DEFAULT_MFA_AMR` such as `"mfa"`, `"otp"`, `"totp"`, `"webauthn"`, `"hwk"`, `"sms"`, `"pin"` or `"challenge_response"`, or `acr` one of `Identity::DEFAULT_MFA_ACR` such as `"aal2"`, `"aal3"`, `"phr"` or `"mfa"`) |
| `Principal#amr` | `Enumerable(String)` | Authentication Method References (`amr` claim) |
| `Principal#acr` | `String?` | Authentication Context Class Reference (`acr` claim) |
| `Principal#has_amr?(method)` | `Bool` | Case-insensitive `amr` membership check |
| `Principal#challenge_authenticated?` | `Bool` | `true` when `amr` includes `"challenge_response"` or `"urn:ietf:params:oauth:grant-type:challenge"` |
| `Principal#social_authenticated?` | `Bool` | `true` when `auth_provider` is present or `amr` includes `"social"` / `"urn:ietf:params:oauth:grant-type:social"` |
| `Principal#auth_provider`, `Identity#provider` | `String?` | Social / identity provider name (`"google"`, `"github"`, etc., from `provider`/`idp` claim or `"social:<provider>"` `cid`) |
| `Principal#social_uid` | `String?` | External provider subject identifier (`social_uid` claim) |
| `Identity.from_claims(payload)` | `Identity` | Builds an `Identity` from a `Hash(String, JSON::Any)` or `Authly::Claims` |
| `Identity#client_id` | `String?` | `"cid"` or `"client_id"` claim |
| `Identity#token_id` | `String?` | `"jti"` claim |
| `Identity#email` / `Identity#email_verified?` | `String?` / `Bool` | `"email"` and `"email_verified"` claims (OIDC / social sign-in) |
| `Identity#key_id` | `String?` | `"kid"` or `"key_id"` claim (cryptographic challenge-response key ID) |

On `HTTP::Server::Context`:
- `context.principal` / `context.principal?` / `context.current_user` / `context.current_user?` returns `Azu::Auth::Principal?` (automatically bridging `context.authly_claims` when `Authly::Handler::Bearer` is used).
- `context.principal!` / `context.current_user!` returns `Azu::Auth::Principal` or raises `Azu::Response::AuthenticationError` (`401`).

### Authenticators (`Azu::Auth::Authenticator`)

| Type | Purpose |
|---|---|
| `Azu::Auth::JWTAuthenticator` | Verifies `HS256`, `HS384`, and `HS512` JWTs (`alg`, HMAC signature in constant time, `exp`, `nbf`, `iss`, `aud`, `leeway`, and an optional revocation `&validator` block) using Crystal's standard library |
| `Azu::Auth::BearerAuthenticator` | Verifies `Authorization: Bearer <token>` against SHA-256 hashed static tokens (compared in constant time) and/or a lookup block `(String, HTTP::Server::Context) -> Principal?` |
| `Azu::Auth::AuthlyAuthenticator(V)` | Wraps an [Authly](https://github.com/azutoolkit/authly) `Authly::TokenVerifier` (`Authly::StrategyTokenVerifier`) or any object responding to `#verify(token : String)`, populates `context.principal` and `context.authly_claims`, and translates `VerificationUnavailable` into `503 Service Unavailable` with `Retry-After: 1`. With `dpop_url:` it also takes DPoP-bound tokens (`Authorization: DPoP`, see [DPoP](#dpop-rfc-9449)) |
| `Azu::Auth::ProcAuthenticator` | Wraps a `(HTTP::Server::Context) -> Principal?` proc |
| `Azu::Auth::ChainAuthenticator` | Tries multiple `Authenticator` instances in sequence until one returns a `Principal` |

### Access requirements (`Azu::Access` and `Azu::RouteOptions`)

| Signature | Returns | Meaning |
|---|---|---|
| `Azu::Access.role(*roles)` | `Access::Requirement` | Requires any of the listed roles (or a higher role in `config.auth.roles`) |
| `Azu::Access.permissions(*perms)`, `Azu::Access.scopes(*scopes)` | `Access::Requirement` | Requires all listed permissions / OAuth 2.0 scopes |
| `Azu::Access.any_permission(*perms)`, `Azu::Access.any_scope(*scopes)` | `Access::Requirement` | Requires at least one of the listed permissions / scopes |
| `Azu::Access.mfa(*amr, acr = nil)` | `Access::Requirement` | Requires multi-factor authentication (`principal.mfa_verified?`), optionally constraining `amr` and/or `acr` |
| `Azu::Access.challenge_response` | `Access::Requirement` | Requires Authly challenge-response MFA (`mfa: true` and `amr` matching `"challenge_response"` or `"urn:ietf:params:oauth:grant-type:challenge"`) |
| `Azu::Access.social(*providers)` | `Access::Requirement` | Requires social login authentication (`principal.social_authenticated?`), optionally constrained to one of `providers` (e.g. `:google`, `:github`) |
| `Azu::Access.authenticated` | `Access::Requirement` | Requires an authenticated principal without a specific role or scope constraint |
| `req_a & req_b` | `Access::Requirement` | Combines two requirements. Permissions, MFA and agent rules add up; the roles of `req_b` replace those of `req_a`, and the `any_permission` lists and social providers become one list, of which one entry is enough. So combine rules of different kinds: `role(:admin) & role(:viewer)` lets a viewer in |
| `req.satisfied_by?(principal, role_hierarchy)` | `Bool` | Evaluates role, permission, scope, social, and MFA constraints against `principal` |

`Azu::RouteOptions` holds per-route security, hygiene, audit, and OpenAPI metadata (`requires`, `public`, `enrolment_exempt`, `csrf_exempt`, `audit`, `audit_action`, `audit_critical`, `summary`, `description`, `max_body_size`, `content_types`, `success_status`, plus shorthand keywords `role:`, `roles:`, `permissions:`, `any_permission:`, `scopes:`, `any_scope:`, `mfa:`, `amr:`, `acr:`, `challenge_response:`, `social:`, `humans_only:`, `agents_allowed:`, `delegation:`) and composes in three layers:
`scope_options.merge(endpoint.route_options).merge(call_site_options)`.

### Policies (`Azu::Policy`)

A route's requirement says who may call an endpoint. A policy says what that caller may do with one record: a
struct that includes `Azu::Policy(Record)` and answers questions with `Bool` methods.

```crystal
record Post, id : Int64, author_id : String, published : Bool

struct PostPolicy
  include Azu::Policy(Post)

  def show? : Bool
    record.published || record.author_id == principal.id
  end

  def update? : Bool
    record.author_id == principal.id || role?(:admin)
  end
end
```

| Inside a policy | Returns | Description |
|---|---|---|
| `principal` | `Auth::Principal` | Who asks |
| `record` | the `Record` type | What they ask about |
| `role?(role)` | `Bool` | Whether the principal has the role, or one above it in `config.auth.roles` |
| `permission?(permission)` | `Bool` | Whether the principal holds the permission |
| `agent?`, `human?` | `Bool` | Whether an [AI agent](agents.md) asks, or a person |

| Inside an endpoint | Returns | Description |
|---|---|---|
| `authorize record, Policy, :question?` | the record, never `nil` | `401` without a principal (before the record is looked at); `404` when the record is `nil`; `403` (`config.auth.forbidden_code` and message) when the policy says no |
| `authorize record, Policy, :question?, hide: true` | the record, never `nil` | As above, but a no is a `404`, for a record whose existence the caller should not learn |
| `allowed?(record, Policy, :question?)` | `Bool` | The answer itself; `false` when nobody is signed in or the record is `nil`. Raises nothing of its own |

`authorize` and `allowed?` are macros: the question is a symbol that becomes a call to the policy's method, so
a question the policy does not define does not compile. `authorize!(role: ...)`, without a record, checks an
access requirement in the action instead.

Questions every policy shares go into a generic base of your own:

```crystal
abstract struct ApplicationPolicy(R)
  include Azu::Policy(R)

  def admin? : Bool
    role?(:admin)
  end
end

struct CommentPolicy < ApplicationPolicy(String)
  def destroy? : Bool
    admin? || record == principal.id
  end
end
```

Two things to know:

- On a `public: true` route `Handler::Authentication` does not read credentials, so there is no principal even
  when the request carries a valid token: `authorize` answers `401` and `allowed?` answers `false` there.
- `Auth::AuditHook` records what the client was answered: a refusal is `Denied` (`403`), and one hidden with
  `hide: true` is recorded as `Failed` with `404`, like any other missing record.

### Handlers and router hooks

| Type | Stage | Purpose |
|---|---|---|
| `Azu::Handler::Authentication` | Pre-routing `HTTP::Handler` | Skips routes where `router.public_route?(context)` is true; otherwise runs the authenticator and `principal.valid?(context)`, answering `401` on missing/invalid credentials or `503` on `Auth::VerificationUnavailable` |
| `Azu::Auth::Authorize` | Post-match `Router::Hook` (`before_dispatch`) | Checks `route.effective_requirement(config.auth)` and the enrolment gate (`principal.enrolment_pending?` or `config.auth.enrolment_gate`), answering `403` when denied |
| `Azu::Auth::AuditHook` | Post-match `Router::Hook` (`around_dispatch` + `after_dispatch`) | Emits `Instrumentation::AuditEvent` records; for `audit_critical: true` routes, writes a `Pending` record before the action and answers `503` (`code: "audit_unavailable"`) if the audit write fails |

## Options

`config.auth` is an `Azu::Auth::Configuration`:

| Option / Builder | Type | Default | Meaning |
|---|---|---|---|
| `enabled?` / `enabled=` | `Bool` | `false` | Installs `Handler::Authentication`, `Auth::Authorize`, `Hygiene::BodyCheck`, and `Auth::AuditHook` in `App#default_handlers`. Automatically becomes `true` when `jwt`, `bearer`, `authenticate`, or `authly` is called |
| `jwt(secret, *, issuer, audience, algorithm = "HS256", leeway = 0, &validator)` | `JWTAuthenticator` | — | Configures HMAC JWT verification. Left out, `secret` is `Azu::Env.secret("JWT_SECRET")`, and `issuer` and `audience` are `JWT_ISSUER` and `JWT_AUDIENCE`; while one is `nil` its claim is not checked. Also sets `bearer_format ||= "JWT"`, and enables `config.auth` |
| `bearer(tokens, &lookup)` | `BearerAuthenticator` | — | Configures Bearer token authentication and enables `config.auth` |
| `authenticate(&block)` | `ProcAuthenticator` | — | Configures a custom authentication block and enables `config.auth` |
| `authly(verifier, *, realm = "authly", provider = false, dpop_url = nil, dpop_verifier = nil, &validator)` | `AuthlyAuthenticator` | — | Configures Authly / `TokenVerifier` authentication, enables `config.auth`, and when `provider: true` mounts Authly's OAuth 2.0 / OIDC provider routes. `dpop_url` (the app's public address) takes DPoP-bound tokens with their proof |
| `authly(*, audience, legacy_tokens = false, realm = "authly", provider = false, dpop_url = nil)` | `AuthlyAuthenticator` | — | The same with Authly's own `StrategyTokenVerifier`, when `authly` is loaded (`ArgumentError` otherwise). Left out, `audience` is `JWT_AUDIENCE` |
| `authenticator` / `authenticator=` | `Authenticator?` | `nil` | The authenticator in use. Assigning one does not set `enabled` |
| `role_hierarchy(*roles)` | `Array(String)` | `[]` | Sets `roles` from lowest to highest privilege and defaults `GET`/`HEAD` to `roles.first` and `POST`/`PUT`/`PATCH`/`DELETE` to `roles[1]? \|\| roles.first` |
| `roles` / `roles=` | `Array(String)` | `[]` | Ordered role names from lowest to highest privilege without changing verb defaults |
| `default_read_role=` / `default_write_role=` | `Symbol \| String` | — | Sets the default role for `GET`/`HEAD` or `POST`/`PUT`/`PATCH`/`DELETE` |
| `default_read_access=` / `default_write_access=` | `Access::Requirement` | — | The same with a requirement in place of a role |
| `default_role(verb, role)` | `Access::Requirement` | — | Sets the default role for a single HTTP verb |
| `verb_defaults` | `Hash(Method, Access::Requirement)` | `{}` | The per-verb defaults these methods set |
| `default_access(verb, requirement)` | `Access::Requirement` | — | Sets the default requirement for a single HTTP verb |
| `default_access` | `Access::Requirement?` | `nil` | Fallback requirement when a verb has no entry in `verb_defaults` |
| `enrolment_gate` | `Proc(Principal, Router::Route, Bool)?` | `nil` | Custom enrolment check returning `true` when allowed or `false` when blocked (`403`) |
| `enrolment_error_code` / `enrolment_error_message` | `String` | `"enrolment_required"` | Error code and message returned on `403` when an account fails the enrolment gate |
| `mfa_gate` | `Proc(Principal, Router::Route, Bool)?` | `nil` | Custom step-up MFA check returning `true` when allowed or `false` when blocked (`403` with `mfa_error_code`) |
| `mfa_error_code` / `mfa_error_message` | `String` | `"mfa_required"` | Error code and message returned on `403` when a route requires MFA and the token has not satisfied it |
| `mfa_www_authenticate` | `String` | `"Bearer error=\"insufficient_user_authentication\", ..."` | `WWW-Authenticate` challenge header set on `403 mfa_required` responses |
| `unauthorized_code` / `unauthorized_message` / `www_authenticate` | `String` | `"unauthorized"` / `"Authentication required"` / `"Bearer"` | Default `401` code, message, and `WWW-Authenticate` header |
| `forbidden_code` / `forbidden_message` | `String` | `"forbidden"` / `"Insufficient permissions"` | Default `403` code and message |
| `security_scheme_name` / `bearer_format` | `String` / `String?` | `"bearerAuth"` / `nil` | OpenAPI security scheme name and optional `bearerFormat` |
| `document_requirements_in_description?` | `Bool` | `false` | Adds each route's requirement to its description in the OpenAPI document |

The rules for AI agents (`agents`, `agent_messages`) are on [Agents](agents.md).

## Behavior

### Request check order

When `config.auth` is enabled, Azu enforces a fixed check order across the request lifecycle:

```mermaid
flowchart TD
    req["Incoming HTTP Request"] --> pub{"Public route?<br/>(public! / public: true)"}
    pub -- no --> auth{"1. Authenticate<br/>(Handler::Authentication)"}
    auth -- missing or invalid --> e401["401 Unauthorized"]
    auth -- store down --> e503["503 Service Unavailable"]
    pub -- yes --> match{"2. Route Match<br/>(Azu::Router)"}
    auth -- valid principal --> match
    match -- path unknown --> e404["404 Not Found"]
    match -- wrong verb --> e405["405 Method Not Allowed + Allow"]
    match -- matched route --> authz{"3. Authorize & Enrolment<br/>(Auth::Authorize)"}
    authz -- insufficient role/scope or enrolment pending --> e403["403 Forbidden"]
    authz -- permitted --> hygiene{"4. Hygiene & CSRF<br/>(413 / 415 / 403)"}
    hygiene -- valid --> contract{"5. Request Contract<br/>(400 / 422)"}
    contract -- valid --> action["6. Endpoint Action<br/>(before_action -> call -> after_action)"]
```

### DPoP (RFC 9449)

A token bound to a key the client holds carries `cnf.jkt`. It is used with `Authorization: DPoP <token>` and a
`DPoP` header: a proof signed by that key for the request's method and URL, with the token's hash. A stolen token is
useless without the key.

- `config.auth.authly(verifier, dpop_url: "https://api.example.com")` takes the `DPoP` scheme. The proof must name
  `dpop_url` and the request's path. Authly 2.3.0 or later checks it (`Authly::DPoP.verify_resource_request`: the
  signature, method, URL, age, token hash, the key in `cnf.jkt`, and a proof used once); without Authly, pass
  `dpop_verifier:`, a `Proc(HTTP::Request, String, Hash(String, JSON::Any), Nil)` that raises to refuse. With
  `dpop_url` and neither, `config.auth.authly` raises `ArgumentError`.
- The principal is built as for a bearer token, with `auth_scheme` `:dpop`. A token with an `act` claim is still an
  `Agent`.
- `AuthlyAuthenticator` and `JWTAuthenticator` refuse a key-bound token sent with the `Bearer` scheme, even
  without `dpop_url`.
- **Nonces.** With `Authly.config.require_dpop_nonce = true` (Authly 2.3.5 or later) a proof must also carry a
  recent `nonce` this server gave out, so proofs cannot be signed in advance. A proof without one is refused
  with `use_dpop_nonce`; the client signs a new proof with the nonce from the `DPoP-Nonce` header and sends the
  request again. Once such a token's signature is verified, the answer carries the next nonce, accepted or
  refused, and `Cache-Control: no-store` unless the endpoint sets its own. Servers behind one address must share
  `dpop_nonce_secret` (or `secret_key`). A browser client on another origin can read the header only when your
  CORS answer lists `DPoP-Nonce` in `Access-Control-Expose-Headers` (`expose_headers:` of `Handler::CORS`). Azu
  gives out no nonces with a `dpop_verifier` of your own unless Authly is loaded with the setting on.

| Request | Status | `error.code` | `WWW-Authenticate` |
|---|---|---|---|
| Key-bound token with `Bearer`, or a bearer token with `DPoP` | `401` | `invalid_token` | `Bearer realm="<realm>", error="invalid_token"` |
| `DPoP` with a missing proof, an invalid one, one used before, or one by another key | `401` | `invalid_dpop_proof` | `DPoP realm="<realm>", error="invalid_dpop_proof", algs="ES256 EdDSA"` |
| `DPoP` with a proof that lacks a current nonce, when Authly asks for one | `401` | `use_dpop_nonce` | `DPoP realm="<realm>", error="use_dpop_nonce", algs="ES256 EdDSA"`, and a nonce in `DPoP-Nonce` |
| `DPoP` without `dpop_url` | `401` | as with no credentials | as with no credentials |

### Boot validation (`Configuration#check_auth_boot!`)

Before binding a socket (`App#start`, `App#validate_pipeline!`, `Configuration#check_boot`), Azu checks that the security configuration is complete and raises `Azu::Configuration::BootError` when:
1. Any route declares `requires:` (or `config.auth` is enabled), but `Azu::Auth::Authorize` is not registered on the router.
2. `Azu::Auth::Authorize` is active, but no `Azu::Handler::Authentication`, `Azu::Auth::AuthenticationStage`, or `Authly::Handler::Bearer` is in the handler pipeline.
3. `Azu::Auth::Authorize` is active, and a route is neither `public: true` nor covered by an explicit `requires:` or verb default.
4. Any route or default references a role name not listed in `config.auth.roles` (when `config.auth.roles` is non-empty).

The routes of a [mounted app](router.md#mounting-another-app) are checked with the `config.auth` that decides about them: that app's own when it is enabled, else the one of the app it is mounted on. The handler pipeline is always that of the app that is started: a mounted app's own handlers do not run.

## Limits

- `Azu::Auth::JWTAuthenticator` verifies HMAC (`HS256`, `HS384`, `HS512`) tokens using Crystal's standard library. For asymmetric algorithms (`RS256`, `ES256`, `EdDSA`), JWKS key rotation, opaque tokens, and OAuth 2.0 / OIDC grants, use `config.auth.authly` with [Authly](https://github.com/azutoolkit/authly).
- Signed JWTs remain valid until their `exp` timestamp (a JWT without `exp` never expires) unless you supply a revocation block to `config.auth.jwt` / `config.auth.authly` or use Authly's revocation store.

## See also

- [Authenticate and authorize requests](../../how-to/middleware/authenticate-and-authorize.md)
- [Protect forms and APIs](../../how-to/middleware/protect-forms-and-apis.md)
- [Agents](agents.md): `Azu::Auth::Agent`, `humans_only!`, `require_delegation`, `Handler::AgentGate`
- [Endpoint](endpoint.md)
- [Router](router.md)
- [Error types](../errors/error-types.md)
