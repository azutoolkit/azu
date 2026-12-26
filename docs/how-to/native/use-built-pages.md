---
description: Give a desktop window to an app whose user interface is built to static files and talks to an Azu API.
---

# Use pages built to files in a desktop app

Some apps have a user interface of their own, built to HTML and JavaScript files, that calls an Azu API. In the window
the shell answers with those files itself, and passes only the API's paths to the app.

## 1. Add the window

```bash
azu generate native
```

It does its work in a project made with `azu new`. What it cannot find it leaves alone, and prints what to add.

## 2. Name the files and the API

Say the built files are in `site/`. In `src-tauri/tauri.conf.json`:

```json
{
  "plugins": {
    "azu": { "server": "notes-server", "assets": "site", "forward": ["/v1/", "/health"] }
  },
  "bundle": { "resources": { "../site": "site" } }
}
```

- `assets` is the folder's name in the bundle. In development it is read from the project's folder, so give both the same name.
- `forward` lists the beginnings of the paths that go to the app. Everything else is a file.

## 3. Check how the pages call the API

- **Same address.** Call `/v1/notes`, not `https://api.example.com/v1/notes`: the page and the API are both
  `app://localhost`. Cookies then work as on one site, and CORS is not involved.
- **Pages by address.** `/bills` is answered with `bills`, `bills.html` or `bills/index.html`. Another address gets `404.html`,
  with status 404. For a single-page app, copy `index.html` to `404.html` after the build.
- **Scripts.** The shell sends a content policy that runs only the scripts the pages were built with. Pages that load
  scripts from another site do not get them.

## 4. Run it

Build the files, then start the window:

```bash
npm run build
azu dev --native
```

There is no hot reload for built files: build again, and open the page again.

## See also

- [The shell's settings](../../reference/api/native.md#the-shell)
- [Build and sign a desktop app](build-and-sign.md)
