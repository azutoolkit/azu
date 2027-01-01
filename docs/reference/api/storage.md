---
description: "Azu::Storage: where an app keeps files. The disk, memory, S3, Google Cloud Storage and mirror services, their methods, STORAGE_URL and the errors."
---

# Storage

`require "azu/storage"` adds one interface over the places files can be kept: a directory, Amazon S3, Cloudflare R2,
MinIO and Google Cloud Storage. It is opt-in (`require "azu"` alone does not load it) and needs no extra shard. It keeps
content under a key; names, types and owners are for your own tables, or for [`azu/storage/cql`](storage-records.md).

<!-- prelude -->
```crystal
require "azu"
require "azu/storage"

service = Azu::Storage.service
key = Azu::Storage.generate_key

service.upload(key, IO::Memory.new("hello"), content_type: "text/plain")
service.download(key) { |chunk| STDOUT.write(chunk) }
service.delete(key)
```

Content is read and written in chunks, so the size of a file does not decide how much memory it takes. An upload to S3 or
Google Cloud Storage holds one part (8 MiB) at a time.

## API

### `Azu::Storage::Service`

| Signature | Returns | Notes |
|---|---|---|
| `upload(key, io, checksum = nil, content_type = nil)` | `Nil` | reads `io` to its end and replaces the file; with another `checksum` than the content's it keeps nothing and raises `IntegrityError` |
| `download(key, range = nil, &)` | `Nil` | yields `Bytes`, each good until the block returns; `range` is `0_i64..99_i64`, both included and within the file |
| `read(key)` | `Bytes` | the whole content, for a file known to be small |
| `delete(key)` | `Nil` | a file that is not there is no error |
| `exist?(key)` | `Bool` | |
| `url(key, expires_in, filename, disposition = "inline", content_type = nil)` | `String` | a signed address of the provider, valid for up to seven days; for the disk and the memory a path of the app, once `Azu::Storage.app` is mounted |
| `url_for_direct_upload(key, expires_in, content_type, content_length, checksum)` | `DirectUpload` | the `url` and `headers` of a `PUT` that sends exactly this file; with the disk and memory a path of [`Azu::Storage.app`](../../how-to/file-handling/serve-files.md) |
| `name` / `name=` | `String` | what `config.storage[name]` finds it by: `disk`, `memory`, `s3`, `gcs`, `mirror` unless you set it |

The block of `download` is captured: leave it by raising, not with `break` or `return`.

### Services

| Service | Keeps files | Chosen by |
|---|---|---|
| `Service::Disk` | in a directory, as `ab/12/ab12...`, readable by the owner only | `STORAGE_URL=disk:storage` or `disk:/var/lib/app` |
| `Service::S3` | in Amazon S3 | `require "azu/storage/s3"` and `STORAGE_URL=s3://bucket?region=eu-west-1`, with `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and, for a temporary key, `AWS_SESSION_TOKEN`; `AWS_REGION` is the default region |
| `Service::S3` | in Cloudflare R2 or MinIO | the same with `&endpoint=https://account.r2.cloudflarestorage.com` |
| `Service::GCS` | in Google Cloud Storage | `require "azu/storage/gcs"` and `STORAGE_URL=gcs://bucket`, with a service account's key file in `GOOGLE_APPLICATION_CREDENTIALS` or its JSON in `GOOGLE_CREDENTIALS`; needs OpenSSL 3.0 |
| `Service::Mirror` | in one service, with copies in others | code only: `Service::Mirror.new(primary, [other])` |
| `Service::Memory` | in the process | `STORAGE_URL=memory:`, and the default in a test process |

`Service::S3` and `Service::GCS` send a request again, twice at most, when the provider is busy (408, 429, 5xx) or cannot be
reached. `part_size=` raises the size of a part; a file has at most 10,000 of them. With an S3 key that may not list the
bucket, `exist?` raises for a file that is not there, because S3 answers 403.

A service of your own subclasses `Azu::Storage::Service`. With `Azu::Storage::Service.register("scheme") { |uri| ... }` it
is chosen by `STORAGE_URL=scheme://...`; the block gets the `URI` and returns the service.

### `Azu::Storage::Service::Mirror`

| Signature | Returns | Notes |
|---|---|---|
| `Mirror.new(primary, mirrors)` | the service | reads, addresses and direct uploads go to `primary` |
| `sync(key, content_type = nil)` | `Nil` | makes the mirrors have what the primary has, a copy or no file; can be repeated |
| `sync_later` | `self` | a job makes the copies from now on; with [`azu/storage/joobq`](../../how-to/file-handling/storage-jobs.md) |
| `later=` | | a `Proc(String, String?, Nil)` called with the key and type after a change, instead of `sync` right away |

A copy that fails is logged and does not undo the upload.

### `Azu::Storage`

| Signature | Returns | Notes |
|---|---|---|
| `Azu::Storage.service` | `Service` | the current app's `config.storage.service` |
| `Azu::Storage.app` | `App` | serves files at signed addresses: [Serve kept files](../../how-to/file-handling/serve-files.md) |
| `Azu::Storage.safe_disposition(wanted, content_type)` | `String` | `"attachment"` for a type that could run scripts |
| `Azu::Storage.generate_key` | `String` | 28 random lowercase letters and digits |
| `Azu::Storage.checksum(io_or_content)` | `String` | the MD5 in Base64, the value of a `Content-MD5` header |
| `Azu::Storage.content_disposition(disposition, filename)` | `String` | a header value for any file name |

## Options

| Option | Type | Default | Environment variable |
|---|---|---|---|
| `config.storage.service` | `Storage::Service` | from `STORAGE_URL` | `STORAGE_URL` |
| `config.storage.secret` | `String` | random outside production and staging, an error there | `STORAGE_SECRET` |
| `config.storage.proxy_cache_control` | `String` | `private, max-age=3600` | |
| `config.storage.add(service)` | `Storage::Service` | | |
| `config.storage[name]` | `Storage::Service` | | |
| `config.storage.transformer` | `Storage::Transformer` | vips or ImageMagick, whichever is installed | |
| `config.storage.max_image_pixels`, `max_image_bytes` | `Int64` | 50,000,000 and 100 MiB | |
| `config.storage.previewers` | `Array(Storage::Previewer)` | Poppler for PDFs, FFmpeg for videos | |
| `config.storage.max_preview_bytes` | `Int64` | 500 MiB | |
| `config.storage.command` | `Storage::Command` | 2 programs at once (`limit`), 30 seconds each (`timeout`), 5 seconds of waiting for a turn (`patience`) | |
| `config.storage.purge_queue`, `mirror_queue`, `analyze_queue` | `String` | `storage_purge`, `storage_mirror`, `storage_analyze` | |

The options from `transformer` on come with the modules that use them: [variants](../../how-to/file-handling/resize-images.md),
[previews](../../how-to/file-handling/preview-files.md) and [jobs](../../how-to/file-handling/storage-jobs.md).

Without `STORAGE_URL` files are kept in memory in a test process (`CRYSTAL_ENV=test` or `pipeline`) and in the directory
`storage` elsewhere. In production and staging the app refuses to boot unless the place was chosen and outlives the
process.

## Errors

| Error | When |
|---|---|
| `Storage::NotFound` | there is no file with this key |
| `Storage::IntegrityError` | the content does not match the checksum given with it |
| `Storage::InvalidKey` | a key is at most 200 letters, digits and `._-`, in parts separated by `/`; never `..` |
| `Storage::ServiceError` | the service refused or could not be reached; `retry?` says whether trying again can help |
| `Configuration::BootError` | `STORAGE_URL` cannot be used, or uploads would be lost |

All but the last are `Azu::Storage::Error`. A message names the service, the status and the provider's error code, never
a key, a file name or an address.

## Instrumentation

Each upload, download and deletion is reported to `Azu::Instrumentation.on_storage` as a `StorageEvent`: `operation`, `service`,
`bytes` (nil for a deletion or a failure), `error` (the class) and `duration`. A download's duration includes what your block
did with the content. The work of a program on a file is reported too: `transform` ([a variant](../../how-to/file-handling/resize-images.md)),
`preview` and `analyze` ([PDFs and videos](../../how-to/file-handling/preview-files.md)). The [development dashboard](../dev/azu-dev.md) shows them in its Storage tab. A service of your own
reports its operations when it wraps them in `observe("upload") { ... }`, whose block answers the bytes.

## See also

- [Storage records](storage-records.md): a row for every file
- [Keep files on disk, S3 or Google Cloud Storage](../../how-to/file-handling/store-files.md)
- [Handle file uploads](../../how-to/file-handling/handle-file-uploads.md)
