---
description: "Azu::Native: run an Azu application as a native desktop app on macOS and Linux, without a network port."
---

# Native apps

{% hint style="warning" %}
Native apps are **experimental**. It was tried in real windows on Linux; on macOS only its tests run, in CI.
{% endhint %}

`require "azu/native"` lets an application run in a desktop window. A desktop shell, the Rust crate in
`native/shell`, opens the window at `app://localhost/`, starts the application and passes the window's requests to it
over a private Unix socket. **No network port is opened.** The router, handlers, sessions, channels and pages stay as
they are.

Without the shell the module changes nothing: the same program is a web server.

[Build a desktop app](../../tutorials/build-a-desktop-app.md) makes one with the Azu CLI: `azu new --native`,
`azu dev --native`, `azu native:build`. This page is the reference for what is in it.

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
| `Azu::Native.development?` | `Bool` | whether `azu dev` started the shell |
| `Azu::Native.data_dir` | `Path` | the folder for this person's files; raises `Native::Error` outside the shell |
| `Azu::Native.call(name, arguments, timeout)` | `JSON::Any` | asks the shell; `timeout: nil` waits, as for a person |
| `Azu::Native.on(event) { \|data\| }` | `Nil` | calls the block for each event of the shell |
| `Azu::Native.on_ready { }` | `Nil` | calls the block once the shell is there; never without one |
| `Azu::Native.available?` | `Bool` | whether native calls can be made: in the shell, or in `Native.fake` |
| `Azu::Native.person_environment` | `Hash(String, String)` | the environment the person opened the app with, for a program it starts |
| `Azu::Native.quit` | `Nil` | closes the app |

`config.native.call_timeout` (10 seconds) is the default timeout.

A call raises `Native::Unsupported` when there is no shell or it does not know the call, `Native::Failed` when it tried
and could not, `Native::TimeoutError`, or `Native::Disconnected` when the shell has closed.

## Native features

They work in any endpoint, job or channel. What belongs to the whole app is set in `on_ready`: an initializer runs before
the shell is connected.

```crystal
require "azu"
require "azu/native"

Azu::Native.on_ready do
  Azu::Native.menu do |bar|
    bar.submenu "File" do |file|
      file.item("New note", keys: "CmdOrCtrl+N") { Azu::Native::Window.visit("/notes/new") }
      file.separator
      file.role :quit
    end
    bar.submenu("Edit", &.roles(:undo, :redo, :separator, :cut, :copy, :paste, :select_all))
  end
  Azu::Native.tray("Notes", &.item("Open") { Azu::Native::Window.show })
  Azu::Native.shortcut("CmdOrCtrl+Shift+N") { Azu::Native::Window.show }
end
```

| Call | Notes |
|---|---|
| `Native::Dialog.open(title, multiple:, directory:, types:)` | the chosen files as `Array(Path)`, empty when cancelled |
| `Native::Dialog.folder(title, directory:)`, `.save(title, name:, directory:, types:)` | a `Path`, or nil |
| `Native::Dialog.message(text, title:, kind:)`, `.confirm(text, title:, kind:, ok:, cancel:)` | `confirm` is a `Bool`; closing the window is a no |
| `Native.notify(title, body)` | plain text |
| `Native.menu { }`, `Native.tray(tooltip) { }`, `Native.remove_tray` | call again to change them |
| `Native.shortcut(keys) { }`, `Native.remove_shortcut(keys)` | keys that work while another program is in front |
| `Native::Window.show`, `.hide`, `.title=`, `.visit(path)` | `visit` opens a page of the app |
| `Native::Keychain.get(name)`, `.set(name, value)`, `.delete(name)` | the system's store for secrets |
| `Native::Updater.check(timeout)`, `.install { \|percent\| }`, `.restart` | signed updates; `check` returns an `Update` with `version` and `notes`, or nil |

On macOS, put the entries of the Edit menu in the menu as above: without them Cmd+C and Cmd+V do not work in the window.
On Linux only `quit` has keys, Ctrl+Q; the page has those of the editing entries without a menu. A page with a
[terminal](#terminal) needs Ctrl+Q for itself, so use an `item` that calls `Native.quit` there: `flag?(:darwin)` in a macro
tells the systems apart.

`item(text, keys:, enabled: true, checked: nil) { }` is an entry, with a check mark when `checked` is a `Bool`. The roles
are `about`, `quit`, `undo`, `redo`, `cut`, `copy`, `paste`, `select_all`, `minimize`, `maximize`, `fullscreen`, `hide`,
`hide_others`, `show_all`, `close_window` and `separator`; Linux leaves out `hide_others` and `show_all`.

### Terminal

`Native::Terminal` runs a program on a terminal of its own; `Native::TerminalChannel` connects one to a page.

```crystal
require "azu"
require "azu/native"

class ShellChannel < Azu::Native::TerminalChannel
  ws "/terminal"

  def start(columns : Int32, rows : Int32) : Azu::Native::Terminal
    Azu::Native::Terminal.new(directory: Path.home, columns: columns, rows: rows)
  end
end
```

The page connects with `?columns=120&rows=40`. Binary messages are the terminal's bytes, both ways. Text messages are
JSON:

| From | Message | Meaning |
|---|---|---|
| page | `{"ack": 1}` | so many binary messages were drawn |
| page | `{"resize": [120, 40]}` | the new size, in cells |
| app | `{"exit": 0, "signal": null}`, `{"exit": null, "signal": "HUP"}` | the program has ended |
| app | `{"error": "..."}` | it did not start |

A page has to send `ack`: after 16 messages without one the output waits, so a program that prints without end does not
fill memory. With [xterm.js](https://xtermjs.org):

```javascript
socket.binaryType = "arraybuffer";
socket.onmessage = ({ data }) => {
  if (typeof data !== "string") terminal.write(new Uint8Array(data), () => socket.send('{"ack":1}'));
};
terminal.onData((text) => socket.send(new TextEncoder().encode(text)));
terminal.onResize(({ cols, rows }) => socket.send(JSON.stringify({ resize: [cols, rows] })));
```

`Terminal.new(command, arguments, directory:, env:, columns:, rows:)` starts the person's shell (`$SHELL`) in their home
folder, 80 by 24, unless told otherwise, and raises `Native::Failed` when the command cannot be started. Without a page:

| Method | Notes |
|---|---|
| `each_output { \|bytes\| }` | what the programs print, until they have ended |
| `write(input)` | types a `String` or `Bytes` |
| `resize(columns, rows)` | 1 to 1000 cells each |
| `wait` | the `Process::Status`; something has to read the output meanwhile |
| `ended?`, `pid` | |
| `close` | hangs up, and kills what has not ended after a second |

Closing the page ends the programs in its terminal. They run in the environment the person opened the app with, without
the app's secrets. Outside the desktop shell a terminal raises `Native::Unsupported`: a web server must not offer one by
mistake.

### Where a feature is missing

| Feature | Where |
|---|---|
| Global shortcuts | `Unsupported` on Linux with Wayland |
| Tray | not shown by every Linux desktop, GNOME without an extension among them |
| Keychain | on Linux `Failed` without a keyring service; nothing is written to a file instead |
| Updates | `Unsupported` without `plugins.updater` in `tauri.conf.json`: `pubkey` and `endpoints`, as for any Tauri app |

## The shell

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
| `alert`, `confirm` | the system's dialog; `prompt` does nothing on macOS |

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
