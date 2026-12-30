---
description: "Mount Azu::Storage.app, link to kept files with signed addresses, and choose between sending the browser to the bucket and sending the file through the app."
---

# Serve kept files

`Azu::Storage.app` answers for the files `azu/storage` keeps. Each address is signed, so nobody can guess or change one.

## 1. Mount it

<!-- prelude -->
```crystal
require "azu"
require "azu/storage/cql"

Azu::App.default.routes { mount Azu::Storage.app, at: "/files" }
```

Set `STORAGE_SECRET` to a long random value. In production the app does not start without it. A new value makes every address
invalid.

## 2. Link to a file

```crystal
def picture(blob : Azu::Storage::Blob) : String
  %(<img src="#{blob.redirect_path}" alt="">)
end

def download_link(blob : Azu::Storage::Blob) : String
  %(<a href="#{blob.redirect_path("attachment")}">Download</a>)
end
```

An attached file has the same methods: `user.avatar.redirect_path`.

| Method | What the browser gets | Use it for |
|---|---|---|
| `redirect_path` | a redirect to S3 or Google Cloud Storage; with the disk, to the app | most pages |
| `proxy_path` | the file itself, through the app | a CDN in front of the app, or a bucket browsers cannot reach |
| `url` | the last address directly, good for five minutes | an answer that is used at once |

The first two stay good until you pass `expires_in: 1.hour`. In a mail, make a whole address of the path with
`Azu::CONFIG.absolute_url(path)`.

## 3. Decide who may see it

Whoever has an address can read the file, without signing in, until it expires or the file is gone. Check the person where you
hand out the address, and give a private file a short life:

```crystal
def contract_path(blob : Azu::Storage::Blob) : String
  blob.redirect_path("attachment", expires_in: 10.minutes)
end
```

## 4. Put a CDN in front

A proxied file may be kept by the browser for an hour, and by no shared cache. When every proxied file is public, say so:

```crystal
Azu::CONFIG.storage.proxy_cache_control = "public, max-age=31536000, immutable"
```

## What is sent

- Images, audio, video, PDF and plain text are shown when you ask for `inline`. HTML, SVG and every other type are always
  downloads: shown, they could run scripts at your app's address.
- `X-Content-Type-Options: nosniff` is always there.
- A player can ask for a part of a file (`Range`), and a browser whether its copy is still good (`ETag`, proxied files only).
- A wrong or expired address is a 404, the same as a file that is gone. A provider that does not answer is a 502.
