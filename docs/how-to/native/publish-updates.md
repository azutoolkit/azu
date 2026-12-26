---
description: Let an installed desktop app find, verify and install its next version with Azu::Native::Updater.
---

# Publish updates for a desktop app

An installed app can replace itself with a newer version. It takes one only when it is signed with your key. On macOS
that works for the `.app`. On Linux it works for an AppImage; a `.deb` is updated by installing the next one.

## 1. Make a key

```bash
npx tauri signer generate -w ~/.tauri/notes.key
```

Keep the private key and its password outside the repository, with a backup. Without the key you cannot update the
apps people have: they would have to install a new one by hand.

## 2. Tell the app where to look

In `src-tauri/tauri.conf.json` add the public key, which is not a secret, and the address:

```json
{
  "bundle": { "createUpdaterArtifacts": true },
  "plugins": {
    "azu": { "server": "notes-server" },
    "updater": {
      "pubkey": "the content of notes.key.pub",
      "endpoints": ["https://example.com/notes/latest.json"]
    }
  }
}
```

Do this before the first release: a version without it cannot update itself.

## 3. Offer the update

```crystal
require "azu"
require "azu/native"

Azu::Native.on_ready do
  next unless Azu::CONFIG.env.production? # an installed app, not `azu dev --native`
  if update = Azu::Native::Updater.check
    if Azu::Native::Dialog.confirm("Version #{update.version} is ready. Install it now?", ok: "Install", cancel: "Later")
      Azu::Native::Updater.install
      Azu::Native::Updater.restart
    end
  end
rescue error : Azu::Native::Error
  Log.info { "No update: #{error.message}" } # without a network, for example
end
```

After an update the app applies its migrations, with a copy of the database made
first.

## 4. Release a version

1. Raise `version` in `shard.yml`.
2. Build on each system with the key:

   ```bash
   export TAURI_SIGNING_PRIVATE_KEY="$(cat ~/.tauri/notes.key)"
   export TAURI_SIGNING_PRIVATE_KEY_PASSWORD="..."
   azu native:build --bundles appimage   # on Linux
   azu native:build --bundles app,dmg    # on macOS
   ```

   Beside each update there is a `.sig` file: `Notes_1.1.0_amd64.AppImage.sig`, `Notes.app.tar.gz.sig`.
3. Upload the files over HTTPS.
4. Upload `latest.json` last. `signature` is the content of the `.sig` file, not its address:

```json
{
  "version": "1.1.0",
  "notes": "Notes can have tags.",
  "pub_date": "2026-12-01T10:00:00Z",
  "platforms": {
    "linux-x86_64": { "url": "https://example.com/notes/Notes_1.1.0_amd64.AppImage", "signature": "..." },
    "darwin-aarch64": { "url": "https://example.com/notes/Notes.app.tar.gz", "signature": "..." }
  }
}
```

Try it once before you rely on it: install the old version, publish the new one, and update.

## See also

- [Build and sign a desktop app](build-and-sign.md)
- [Tauri's updater](https://tauri.app/plugin/updater/), which reads these settings
