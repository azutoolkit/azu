---
description: Serve React, Vue or Svelte pages from Azu endpoints with Inertia, with typed props and validation errors on the form.
---

# Build Inertia pages

Before you start: an app set up with [Vite](../templates/use-vite.md). The steps use React and the Inertia 3
client; Vue and Svelte differ only in the client adapter. For an Inertia 1 or 2 client set
`config.inertia.initial_page = Azu::Inertia::InitialPage::Attribute`.

{% stepper %}
{% step %}
#### Install the client

```bash
npm install react react-dom @inertiajs/react
npm install --save-dev @vitejs/plugin-react
```

Add `react()` from `@vitejs/plugin-react` to the plugins in `vite.config.js`, and make `frontend/app.jsx` the
entry.
{% endstep %}

{% step %}
#### Write the root template

`public/templates/app.jinja`. `csrf_meta()` prints the token the client sends with every write; the app
hands it to the template (last step).

```jinja
<!doctype html>
<html>
  <head>
    <meta charset="utf-8">
    {{ csrf_meta() }}
    {{ vite_react_refresh() }}
    {{ vite_tags("frontend/app.jsx") }}
  </head>
  <body>
    {{ inertia_root }}
  </body>
</html>
```
{% endstep %}

{% step %}
#### Start the client

`frontend/app.jsx`:

```jsx
import { createInertiaApp, router } from "@inertiajs/react"
import { createRoot } from "react-dom/client"

const csrf = document.querySelector('meta[name="csrf-token"]')?.content
router.on("before", event => {
  if (csrf) event.detail.visit.headers["X-CSRF-TOKEN"] = csrf
})

createInertiaApp({
  resolve: name => {
    const pages = import.meta.glob("./pages/**/*.jsx", { eager: true })
    return pages[`./pages/${name}.jsx`]
  },
  setup({ el, App, props }) {
    createRoot(el).render(<App {...props} />)
  },
})
```
{% endstep %}

{% step %}
#### Answer with a page

<!-- prelude -->
```crystal
require "azu"
require "azu/vite"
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

`frontend/pages/Users/Index.jsx` receives the props:

```jsx
export default function Index({ users }) {
  return <ul>{users.map(name => <li key={name}>{name}</li>)}</ul>
}
```
{% endstep %}

{% step %}
#### Mount the handler

After the rescuer, before your own handlers. `template_data` gives the root template the CSRF token:

```crystal
module MyApp
  include Azu

  configure do |config|
    config.inertia.template_data { |context| {"csrf_token" => Azu::Handler::CSRF.token(context)} }
  end
end

MyApp.start [
  Azu::Handler::Rescuer.new,
  Azu::Inertia::Handler.new,
  Azu::Handler::CSRF.new,
  Azu::Handler::Static.new,
] of HTTP::Handler
```
{% endstep %}
{% endstepper %}

## Show validation errors

An endpoint whose request contract fails sends the browser back to the form, and the page gets the messages
in `props.errors`. Nothing is needed on the server beyond the contract:

```crystal
struct CreateUserRequest
  include Azu::Request

  getter name : String = ""

  validate name, presence: true, message: "must be present"
end

struct CreateUser
  include Azu::Endpoint(CreateUserRequest, Azu::Response::Empty)

  post "/users"

  def call : Azu::Response::Empty
    redirect to: "/users", status: 303
  end
end
```

In the page, Inertia's form helper reads them:

```jsx
import { useForm } from "@inertiajs/react"

export default function New() {
  const form = useForm({ name: "" })
  return (
    <form onSubmit={event => { event.preventDefault(); form.post("/users") }}>
      <input value={form.data.name} onChange={event => form.setData("name", event.target.value)} />
      {form.errors.name && <p>{form.errors.name}</p>}
      <button disabled={form.processing}>Create</button>
    </form>
  )
}
```

Set `INERTIA_SECRET` in production: it signs the cookie the errors travel in.

## Share props with every page

```crystal
module MyApp
  include Azu

  configure do |config|
    config.inertia.share { |context| {path: context.request.path} }
  end
end
```

## Test a page

<!-- skip -->
```crystal
require "azu/testing"
require "azu/inertia/testing"

it "lists users" do
  page = client.get("/users", headers: Azu::Inertia.headers).inertia
  page.component.should eq "Users/Index"
  page.props["users"].as_a.size.should eq 2
end
```

## See also

- [Inertia](../../reference/api/inertia.md)
- [Use Vite](../templates/use-vite.md)
- [Create an endpoint](create-endpoint.md)
