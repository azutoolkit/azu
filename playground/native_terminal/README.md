# Native terminal

A desktop app for macOS and Linux made with Azu: terminals in tabs, and a panel that asks a model about what is on the
screen. It opens no network port.

It was made with `azu new native_terminal --native`, and what it does not need (a database among it) was taken out.

## Run it

You need the [Azu CLI](https://azutoolkit.org/docs/cli/), Node.js 22 or newer, [Rust](https://rustup.rs) and, on Linux,
`libwebkit2gtk-4.1-dev`.

```bash
cd playground/native_terminal
shards install
npm install
azu dev --native      # the window; the first build takes some minutes
azu native:build      # the installer
crystal spec
```

The assistant asks Claude, with the key you type in the panel. To ask a model on your own computer instead, copy
`.env.example` to `.env` and set `AI_PROVIDER`, `AI_MODEL` and `AI_URL`.

## Where things are

| File | Shows |
| --- | --- |
| `src/channels/shell_channel.cr` | A shell on a page: `Azu::Native::TerminalChannel` |
| `frontend/shell.js` | The page's side of it, with [xterm.js](https://xtermjs.org): drawing, sizes, `ack` |
| `src/initializers/native.cr` | The menu, different per system, and a shortcut that works from any program |
| `src/channels/command_channel.cr` | How a menu entry reaches the page |
| `src/assistant/key.cr`, `keychain_client.cr` | A key in the system's keychain, and a model client that uses it |
| `src/endpoints/questions/create_endpoint.cr` | An answer that is streamed, and ends when the person presses Stop |

## What it is careful about

- **The key** goes to the keychain. The page learns only whether there is one.
- **The screen** is sent to the model only when the box is ticked, since a terminal may show secrets.
- **What the model writes** is shown as text. A command it suggests is put at the prompt when you press the button, and
  runs when you press Enter. Several lines are never put there, because the first ones would run at once.
