---
description: "The vite_tags template function and config.vite: tags from the Vite dev server in development and from the build manifest elsewhere."
---

# Vite

`require "azu/vite"` adds the `vite_tags` template function. It is opt-in (`require "azu"` alone does not load
it) and needs no extra shard. It writes the tags for a [Vite](https://vite.dev) frontend: from the dev server
while it runs, from the build's manifest otherwise. It does not run Vite or Node.

```jinja
<head>
  {{ vite_tags("frontend/app.ts") }}
</head>
```

After `vite build` this prints the entry's style sheets, its script and a `modulepreload` link for each chunk
it imports:

```html
<link rel="stylesheet" href="/build/assets/app-9a2b.css">
<script type="module" src="/build/assets/app-4f1c.js"></script>
<link rel="modulepreload" href="/build/assets/vendor-77aa.js">
```

## API

### Template functions

| Function | Prints |
|---|---|
| `vite_tags(entry, ..., nonce=none)` | the tags for one or more entries; a chunk two entries share is written once |
| `vite_react_refresh(nonce=none)` | the preamble `@vitejs/plugin-react` needs, before `vite_tags`; nothing unless the dev server runs |

An entry is named as in the Vite configuration's `build.rollupOptions.input`, relative to the project
(`frontend/app.ts`). A style sheet can be an entry (`frontend/print.css`). `nonce` is put on every script and
style tag.

### `Azu::Vite`

| Signature | Returns | Notes |
|---|---|---|
| `Azu::Vite.tags(entries, config = Azu::Vite.config, nonce: nil)` | `String` | what `vite_tags` prints |
| `Azu::Vite.react_refresh(config = Azu::Vite.config, nonce: nil)` | `String` | |
| `Azu::Vite.config` | `Vite::Configuration` | the current app's `config.vite` |

## Options

| Option | Type | Default | Meaning |
|---|---|---|---|
| `config.vite.public_directory` | `String` | `public` | the directory the static handler serves |
| `config.vite.build_directory` | `String` | `build` | Vite's `build.outDir`, below the public directory |
| `config.vite.base` | `String` | `/build/` | where built files are served from; a CDN URL works |
| `config.vite.hot_file` | `String` | `public/hot` | the file that holds the dev server's URL while it runs |
| `config.vite.manifest_path` | `String` | `public/build/.vite/manifest.json` | |
| `config.vite.entrypoints` | `Array(String)` | empty | entries the boot check looks for |

## Behavior

- **Dev server.** When the hot file exists and holds an `http://` or `https://` address, the tags load
  `@vite/client` and each entry from that address. The file is written by a plugin in the Vite configuration
  ([Use Vite](../../how-to/templates/use-vite.md) has it) and removed when the server stops.
- **Strict environments.** In `production` and `staging` the hot file is ignored: a file left in a deploy
  would otherwise make every visitor load scripts from the address in it.
- **Manifest.** In a strict environment the manifest is read once. Elsewhere it is read again when the file
  changes, so `vite build --watch` works without a restart.
- **Missing entry.** An entry the manifest does not have, or a missing manifest, raises
  `Azu::Vite::MissingEntry` when the template renders.
- **Boot check.** Unless the dev server runs, `App#start` raises `Configuration::BootError` when an entry in
  `config.vite.entrypoints` is not in the manifest, and in a strict environment also when there is no
  manifest. A process started with `CRYSTAL_ENV=test` is exempt from the strict rule. Templates are not
  scanned: only declared entries are checked at boot.
- **Caching.** Built file names carry a content hash. Serve `/build/assets` with a long lifetime.

## Limits

- No `integrity` attributes and no legacy (`nomodule`) bundles.
- Assets a style sheet or script refers to in development are requested from the dev server only when the
  Vite configuration sets `server.origin`.
- One build per app: one manifest and one base.

## See also

- [Use Vite](../../how-to/templates/use-vite.md)
- [Template helpers](helpers.md)
- [Template engine](engine.md)
