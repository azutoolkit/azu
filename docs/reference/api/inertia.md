---
description: "Azu::Inertia: endpoints that answer with a page component and typed props, and the handler that speaks the rest of the Inertia protocol."
---

# Inertia

`require "azu/inertia"` lets an endpoint answer with a page component and its props, for a frontend built with
[Inertia](https://inertiajs.com) (React, Vue or Svelte). It is opt-in (`require "azu"` alone does not load it)
and needs no extra shard. It speaks the server side of the protocol; the client adapters come from npm. It
does not render pages on the server (no SSR).

```crystal
require "azu"
require "azu/inertia"

struct UsersProps
  include JSON::Serializable

  getter users : Array(String)

  def initialize(@users : Array(String))
  end
end

struct UsersIndex
  include Azu::Endpoint(Azu::Request, Azu::Inertia::Response(UsersProps))

  get "/users"

  def call : Azu::Inertia::Response(UsersProps)
    Azu::Inertia.render "Users/Index", UsersProps.new(["Ada", "Grace"])
  end
end
```

A first visit to `/users` gets the root template with the page object in it (see `initial_page` under
[Options](#options)). A visit the Inertia client makes (`X-Inertia: true`) gets the page object as JSON:

```json
{"component": "Users/Index", "props": {"users": ["Ada", "Grace"], "errors": {}}, "url": "/users", "version": "3f2a..."}
```

## API

### `Azu::Inertia`

| Signature | Returns | Notes |
|---|---|---|
| `Azu::Inertia.render(component, props)` | `Inertia::Response(Props)` | `props` serializes to a JSON object: a `JSON::Serializable` type, a NamedTuple or a Hash |
| `Azu::Inertia.request?(request)` | `Bool` | whether the Inertia client made the request |
| `Azu::Inertia.location(context, url)` | `Nil` | a full page visit to `url`: `409` with `X-Inertia-Location` for the client, `302` otherwise |
| `Azu::Inertia.config` | `Inertia::Configuration` | the current app's `config.inertia` |

### `Azu::Inertia::Response(Props)`

The response type of an Inertia endpoint. `Props` is what the OpenAPI document describes when it is
`JSON::Serializable`.

### `Azu::Inertia::Handler`

Mount it after the rescuer. For requests from the Inertia client it:

- answers a `GET` whose `X-Inertia-Version` is not the current version with `409` and `X-Inertia-Location`,
  so a client built from older assets loads the page in full;
- turns a `302` after `PUT`, `PATCH` or `DELETE` into `303`;
- sends a request refused with `Response::ValidationError` by another handler back to its form.

Other requests pass through untouched.

### Root template

The template named by `config.inertia.root_template` gets two variables:

| Variable | Value |
|---|---|
| `inertia_root` | the page object and the element the client mounts on, ready to print |
| `inertia_page` | the page object as a JSON string, for a root element of your own |

`config.inertia.template_data { |context| {"csrf_token" => Azu::Handler::CSRF.token(context)} }` adds
variables of your own (a `Hash(String, String)`, computed on a first visit only).

### Testing

`require "azu/inertia/testing"` (after `azu/testing`) adds:

| Signature | Returns | Notes |
|---|---|---|
| `response.inertia` | `Inertia::TestPage` | `component`, `props` (`JSON::Any`), `url`, `version`; read from the JSON body or from the page a first visit carries |
| `Azu::Inertia.headers(version = current)` | `HTTP::Headers` | what the Inertia client sends |

## Options

| Option | Type | Default | Meaning |
|---|---|---|---|
| `config.inertia.root_template` | `String` | `app.jinja` | the template of a first visit |
| `config.inertia.root_id` | `String` | `app` | the id of the element the client mounts on |
| `config.inertia.initial_page` | `InitialPage` | `Script` | where a first visit carries the page: `Script` is `<script data-page="app" type="application/json">` (Inertia 3), `Attribute` is `data-page` on the root element (Inertia 1 and 2) |
| `config.inertia.version` | `String` | digest of the build manifest | the asset version; empty while there is no manifest |
| `config.inertia.manifest_path` | `String` | `public/build/.vite/manifest.json` | the file the default version is a digest of |
| `config.inertia.share { \|context\| ... }` | block | none | props every page gets; the block returns a JSON object |
| `config.inertia.flash` | `Inertia::Flash` | a signed cookie | where validation errors wait for the next page |
| `config.inertia.secret` | `String` | `INERTIA_SECRET` | signs that cookie |

## Behavior

- **Validation.** When an endpoint refuses an Inertia request with `Response::ValidationError` (a failed
  request contract, `unprocessable!`), the answer is not the `422` document: it is a `303` back to the page the
  request came from (the `Referer`, when it is a page of this site; `/` otherwise), and that page gets
  `props.errors`, one message per field (under `base` when the error names no field). With an `X-Inertia-Error-Bag` header the errors are nested under
  the bag's name. A request that is not Inertia's still gets the `422`.
- **Errors storage.** The default keeps the errors in a cookie (`azu_inertia_errors`: signed, `HttpOnly`, one
  minute, read once). `INERTIA_SECRET` signs it and must be the same on every node; like any
  `Azu::Env.secret` it is random per process outside strict environments and required inside them. Errors
  that do not fit in a cookie (about 3 KB) are dropped. An app with a session can keep them there: subclass
  `Azu::Inertia::Flash` and set `config.inertia.flash`.
- **`props.errors`.** Always present, an empty object when there are none.
- **Shared props.** Merged under the page's own: a page prop of the same name wins.
- **Partial reloads.** When `X-Inertia-Partial-Component` names the page's component, `X-Inertia-Partial-Data`
  keeps only the props it lists and `X-Inertia-Partial-Except` drops the ones it lists. `errors` is always sent.
- **Caching.** Both kinds of answer carry `Vary: X-Inertia`.
- **Escaping.** In the script element every `<` of the page object is written `\u003c`; in a `data-page` attribute
  the page object is HTML-escaped.

## Limits

- Props are computed before they are filtered: there are no lazy, deferred or merged props, and no
  server-side rendering.
- CSRF: the token cookie is `HttpOnly`, so the client cannot read it. Hand the token to the root template
  with `config.inertia.template_data`, print it with `csrf_meta()` and send its content as `X-CSRF-TOKEN` ([Build Inertia pages](../../how-to/endpoints/build-inertia-pages.md)
  shows it).
- The version check covers `GET` only, as the protocol says.

## See also

- [Build Inertia pages](../../how-to/endpoints/build-inertia-pages.md)
- [Vite](../templates/vite.md)
- [Testing](testing.md)
- [Response](response.md)
