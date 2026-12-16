---
description: Build an Azu app's scripts and styles with Vite, with hot module replacement in development and hashed files in production.
---

# Use Vite

Before you start: an Azu app that renders Jinja templates, and Node 20 or newer.

{% stepper %}
{% step %}
#### Install Vite

```bash
npm install --save-dev vite
```

Add the scripts to `package.json`:

```json
{
  "type": "module",
  "scripts": {
    "dev": "vite",
    "build": "vite build"
  }
}
```
{% endstep %}

{% step %}
#### Configure the build

`vite.config.js`. The small plugin writes `public/hot` while the dev server runs; that file is how the app
knows to load from it.

```js
import { defineConfig } from "vite"
import fs from "node:fs"

const hotFile = "public/hot"

const azu = () => ({
  name: "azu",
  configureServer(server) {
    server.httpServer?.once("listening", () => {
      fs.writeFileSync(hotFile, `http://localhost:${server.httpServer.address().port}`)
    })
    const clean = () => fs.rmSync(hotFile, { force: true })
    process.on("exit", clean)
    for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => process.exit())
  },
})

export default defineConfig({
  plugins: [azu()],
  publicDir: false,
  build: {
    outDir: "public/build",
    manifest: true,
    rollupOptions: { input: ["frontend/app.js"] },
  },
})
```

Add `public/hot` and `public/build` to `.gitignore`.
{% endstep %}

{% step %}
#### Write an entry

`frontend/app.js`:

```js
import "./app.css"

console.log("ready")
```
{% endstep %}

{% step %}
#### Load it from the layout

Require the module and declare the entry, so a deploy without its build does not start:

```crystal
require "azu"
require "azu/vite"

module MyApp
  include Azu

  configure do |config|
    config.vite.entrypoints = ["frontend/app.js"]
  end
end
```

In the layout template:

```jinja
<head>
  {{ vite_tags("frontend/app.js") }}
</head>
```
{% endstep %}

{% step %}
#### Run it

In development run the dev server beside the app. A change to a script or a style reaches the browser
without a reload:

```bash
npm run dev
```

For production build once before the app starts:

```bash
npm run build
```
{% endstep %}
{% endstepper %}

## Use React

Add `@vitejs/plugin-react` to the Vite plugins and print its preamble before the tags:

```jinja
{{ vite_react_refresh() }}
{{ vite_tags("frontend/app.jsx") }}
```

## See also

- [Vite](../../reference/templates/vite.md)
- [Render HTML templates](render-html-templates.md)
