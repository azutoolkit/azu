---
description: Build installers for macOS and Linux in CI, and sign and notarize the macOS app so that it opens on other computers.
---

# Build and sign a desktop app

This guide is for a project made with `azu new --native` or `azu generate native`.

{% hint style="warning" %}
Signing with an Apple certificate and notarizing were not tried by the Azu project itself. Both are done by
[Tauri](https://tauri.app/distribute/sign/macos/), whose guide is the reference.
{% endhint %}

## Before the first release

1. In `src-tauri/tauri.conf.json` set `identifier` to a name of your own, such as `com.yourcompany.notes`. The person's data
   is kept under it, so it can never change.
2. Make the icons from one square PNG of 1024 pixels: `npx tauri icon my-icon.png`.
3. Commit `src-tauri/Cargo.lock`.

## Build each system on its own

A `.deb` needs Linux and a `.dmg` needs macOS. On Linux, build on the oldest release you support: a program does not start on
a system older than the one it was built on. A GitHub Actions job:

```yaml
jobs:
  desktop:
    strategy:
      matrix:
        os: [ubuntu-24.04, macos-15]
    runs-on: ${{ matrix.os }}
    steps:
      - uses: actions/checkout@v4
      - uses: crystal-lang/install-crystal@v1
      - uses: actions/setup-node@v4
        with: { node-version: 22 }
      - if: runner.os == 'Linux'
        run: sudo apt-get update && sudo apt-get install -y libwebkit2gtk-4.1-dev libsqlite3-dev libssl-dev libyaml-dev libxml2-dev libevent-dev
      - if: runner.os == 'macOS'
        run: brew install openssl@3 bdw-gc pcre2 libyaml
      - run: shards install && npm ci
      # `azu` installed as its documentation says
      - run: azu native:build
```

`azu native:build` puts the server's libraries into the program. It stops, and names them, when some would be missing on another
computer.

## Sign the macOS app

macOS stops an app from the internet that is not signed and notarized. You need a paid Apple developer account and a
"Developer ID Application" certificate. Give these to the build, from your CI's secrets:

| Variable | Holds |
| --- | --- |
| `APPLE_CERTIFICATE` | the certificate with its key, a `.p12` file in base64 |
| `APPLE_CERTIFICATE_PASSWORD` | the password of that file |
| `APPLE_SIGNING_IDENTITY` | its name, such as `Developer ID Application: Your Company (TEAMID)` |
| `APPLE_ID`, `APPLE_PASSWORD`, `APPLE_TEAM_ID` | the account that notarizes. The password is an app-specific one |

The window and the server inside it are both signed. On your own computer the certificate is in the keychain, and
`APPLE_SIGNING_IDENTITY` is enough to sign.

Check the result on a Mac:

```bash
codesign --verify --deep --strict --verbose=2 "Notes.app"
spctl --assess --type execute --verbose "Notes.app"
```

{% hint style="danger" %}
Never put a certificate, a password or a signing key into the repository or into `.env`.
{% endhint %}

## See also

- [Publish updates for a desktop app](publish-updates.md)
- [Native apps](../../reference/api/native.md)
