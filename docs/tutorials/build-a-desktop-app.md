---
description: "Build a desktop app for macOS and Linux with the Azu CLI: pages in React, SQLite on the person's computer, a menu, a file dialog and an installer."
---

# Build a desktop app

## What you'll build

You'll build Jotter, a notebook a person installs and opens from their menu. It has a window of its own, keeps its data on
their computer, and opens no network port. You write it as any Azu app: endpoints in Crystal, pages in React.

## Prerequisites

- [Getting started](getting-started.md)
- The [Azu CLI](https://azutoolkit.org/docs/cli/), Crystal 1.22.1 or newer, and Node.js 22 or newer
- [Rust](https://rustup.rs), which the window is built with. You will not write any
- On Linux: `apt install libwebkit2gtk-4.1-dev` on Debian and Ubuntu

## Step 1: Make the project

```bash
azu new jotter --native
cd jotter
npm install
```

The project is a web project with [Inertia](../reference/api/inertia.md) pages and SQLite, plus `src-tauri/`, which describes the window.

## Step 2: Add notes

```bash
azu generate scaffold Note title:string body:text --inertia
azu db:setup
azu doctor
azu dev --native
```

`azu doctor` names what is missing on your computer: Rust, Node.js or WebKitGTK, for example.

The first start builds the window, which takes some minutes. Then it opens. Its first page is the welcome page, so send
people to their notes instead, in `src/endpoints/welcome/index_endpoint.cr`:

<!-- skip -->
```crystal
module Jotter
  struct Welcome::IndexEndpoint
    include Azu::Endpoint(Welcome::IndexRequest, Azu::Response::Empty)

    get "/"

    def call : Azu::Response::Empty
      redirect to: "/notes", status: 303
    end
  end
end
```

Save it, and the window opens again on the notes. Change a page in `frontend/pages/Notes/`, and it changes in place.

## Step 3: Give the menu something to do

The menu is in `src/initializers/native.cr`. Add a menu after the app's own:

<!-- skip -->
```crystal
bar.submenu "Notes" do |notes|
  notes.item("New note", keys: "CmdOrCtrl+N") { Azu::Native::Window.visit("/notes/new") }
end
```

`visit` opens a page of the app, as a link would.

## Step 4: Save a note to a file

A dialog of the system asks where. Add `src/endpoints/notes/export_endpoint.cr`:

<!-- skip -->
```crystal
module Jotter
  struct Notes::ExportRequest
    include Azu::Request

    getter id : Int64
  end

  struct Notes::ExportEndpoint
    include Azu::Endpoint(Notes::ExportRequest, Azu::Response::Empty)

    post "/notes/:id/export"

    def call : Azu::Response::Empty
      note = Note.find!(export_request.id)
      if path = Azu::Native::Dialog.save("Export the note", name: "note.txt")
        File.write(path, "#{note.title}\n\n#{note.body}\n")
      end
      redirect to: "/notes/#{note.id}", status: 303
    end
  end
end
```

Then a button in `frontend/pages/Notes/Show.jsx`, beside Edit. The page sends JSON, so the id goes into the body:

```jsx
<button className="btn" onClick={() => router.post(`/notes/${record.id}/export`, { id: record.id })}>Export</button>
```

The other calls (notifications, the keychain, terminals, shortcuts) work the same way:
[Native features](../reference/api/native.md#native-features).

## Step 5: Build the installer

Choose your own `identifier` in `src-tauri/tauri.conf.json` first. People's data is kept under it, so it must not change
later. Then:

```bash
azu native:build
```

This makes a `.deb` on Linux, and an `.app` and a `.dmg` on macOS. Whoever installs it needs no Crystal, Rust or Node.js.

## Step 6: Change it later

Add a field with a migration, as in any app, and raise `version` in `shard.yml`:

```bash
azu generate migration add_tag_to_notes tag:string?
azu db:migrate
azu native:build
```

On the first start after the update the app copies the person's database and applies the migration, before the window shows a page.

## Next steps

- [Build and sign a desktop app](../how-to/native/build-and-sign.md)
- [Publish updates for a desktop app](../how-to/native/publish-updates.md)
- [`playground/native_terminal/`](https://github.com/azutoolkit/azu/tree/master/playground/native_terminal), a terminal with tabs and an assistant
