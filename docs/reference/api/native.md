---
description: "Azu::Native: run an Azu application as a native desktop app on macOS and Linux, without a network port."
---

# Native apps

{% hint style="warning" %}
Native apps are **experimental**. The parts described here work on Linux; macOS is built and tested in CI only.
{% endhint %}

`require "azu/native"` lets an application run in a desktop window. A desktop shell, the Rust crate in
`native/shell`, opens the window at `app://localhost/`, starts the application and passes the window's requests to it
over a private Unix socket. **No network port is opened.** The router, handlers, sessions, channels and pages stay as
they are.

Without the shell the module changes nothing: the same program is a web server.

```crystal
require "azu/env"
require "azu/native/boot"

Azu::Native.boot(secrets: ["CSRF_SECRET", "SESSION_SECRET"])
Azu::Env.load_all

require "azu"
require "azu/native"
```

## What an installed app gets

An installed app has no deployment to configure it, so `Azu::Native.boot` prepares what a server gets from one. Call it
before `require "azu"`, which reads the environment.

| Value | In an installed app |
|---|---|
| `CRYSTAL_ENV` | `production` |
| the names in `secrets:` | random, made on the first start and kept in `secrets.json` (mode 0600) in the data folder |
| `DATABASE_URL` | the SQLite file `database:` (default `app.db`) in the data folder; `database: nil` leaves it alone |

These replace variables of the same name: a `DATABASE_URL` exported in the terminal an app is started from does not
decide where its data goes. In development the project's own values are kept.

## API

### `Azu::Native`

| Signature | Returns | Notes |
|---|---|---|
| `Azu::Native.boot(secrets = [], database = "app.db")` | `Nil` | does nothing outside the shell |
| `Azu::Native.running?` | `Bool` | whether the shell started this program |
| `Azu::Native.data_dir` | `Path` | the folder for this person's files; raises `Native::Error` outside the shell |
| `Azu::Native.call(name, arguments, timeout)` | `JSON::Any` | asks the shell; `timeout: nil` waits, as for a person |
| `Azu::Native.on(event) { \|data\| }` | `Nil` | calls the block for each event of the shell |

`config.native.call_timeout` (10 seconds) is the default timeout.

A call raises `Native::Unsupported` when there is no shell or it does not know the call, `Native::Failed` when it tried
and could not, `Native::TimeoutError`, or `Native::Disconnected` when the shell has closed.

### The shell

The shell reads `plugins.azu` in its `tauri.conf.json`:

| Setting | Meaning |
|---|---|
| `server` | the application's program, as named in `bundle.externalBin` |
| `arguments` | what it is started with |
| `assets`, `forward` | for a user interface built to files: its resource folder, and the paths that still go to the application, such as `/v1/` |

Without `assets` every request goes to the application, as Inertia and Jinja pages need. A bundled application is
started in the resource folder `app`, where it finds its `public/`.

## What differs from a browser

| | In the window |
|---|---|
| Cookies | kept by the shell (mode 0600) until they expire, also session cookies; `document.cookie` is empty |
| Redirects | followed by the shell; `response.url` and `response.redirected` of `fetch` do not show them |
| Client address | none: `Handler::Throttle` lets requests pass, with one warning |
| Event streams | `EventSource`, or `fetch` with `Accept: text/event-stream`; another streamed response arrives when it is complete |
| Links to other sites | open in the person's browser |

## Security

* The sockets are in a folder only this user can open; the application refuses to start in any other.
* `Origin`, `Host`, `Cookie` and `X-Forwarded-*` headers of a page are replaced by the shell's own.
* Files in `assets` get a content policy that runs only the scripts they were built with. For pages the application
  renders, `Handler::SecurityHeaders` decides, as on the web.
* HTTP/3 opens a port, so an application that turns it on does not start in the shell.

## Testing

`Azu::Native.fake` puts a stand-in in place of the shell:

```crystal
require "azu"
require "azu/native/testing"

Azu::Native.fake do |shell|
  shell.answer("app.info") { {name: "Notes"} }
  Azu::Native.call("app.info")["name"] # => "Notes"
  shell.calls.map(&.name)              # => ["app.info"]
  shell.emit("menu", {id: "new"})
end
```

`shell.fail(call, message)` lets a call fail. A call without an answer is `Unsupported`.
