---
description: "Keep uploaded files in a directory while you develop and in S3, Cloudflare R2, MinIO or Google Cloud Storage in production, with the same code."
---

# Keep files on disk, S3 or Google Cloud Storage

Write the code once against `Azu::Storage.service` and choose the place with `STORAGE_URL`.

## 1. Load it

Require the providers the app may use:

<!-- prelude -->
```crystal
require "azu"
require "azu/storage"
require "azu/storage/s3"
```

## 2. Keep a file

Keep the key in your own table, with the name and type of the file. Never use the name a visitor gave as the key.

<!-- prelude -->
```crystal
def keep(io : IO, content_type : String) : String
  key = Azu::Storage.generate_key
  Azu::Storage.service.upload(key, io, content_type: content_type)
  key
end
```

## 3. Give it back

An address of the provider spares your app the transfer. For the disk it is a path of your app, which
[`Azu::Storage.app`](serve-files.md) answers:

```crystal
def address(key : String, filename : String) : String
  Azu::Storage.service.url(key, 5.minutes, filename, disposition: "attachment")
end

def stream(key : String, output : IO) : Nil
  Azu::Storage.service.download(key) { |chunk| output.write(chunk) }
end
```

Serve a visitor's file as an `attachment`. An HTML or SVG file shown `inline` runs its scripts at the address it is served
from.

## 4. Choose the place

| Where | Variables |
|---|---|
| A directory on a volume | `STORAGE_URL=disk:/var/lib/app` |
| Amazon S3 | `STORAGE_URL=s3://bucket?region=eu-west-1`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` |
| Cloudflare R2 | `STORAGE_URL=s3://bucket?region=auto&endpoint=https://account.r2.cloudflarestorage.com` and the same two |
| Google Cloud Storage | `require "azu/storage/gcs"`, `STORAGE_URL=gcs://bucket`, `GOOGLE_APPLICATION_CREDENTIALS=/run/secrets/key.json` |

Keep the bucket private, and give the key only the right to read, write and delete its objects. Set a lifecycle rule that
deletes incomplete multipart uploads: a process that is killed cannot take its parts back.

## 5. Move to another place

Mirror to the new service, copy the older files with `sync`, and then make it the only one:

```crystal
disk = Azu::Storage::Service::Disk.new("/var/lib/app")
mirror = Azu::Storage::Service::Mirror.new(disk, [Azu::Storage.service])

Azu::CONFIG.storage.service = mirror

%w[key1 key2].each { |key| mirror.sync(key) }
```

## 6. Test it

In a test process files are kept in memory, so specs need no bucket:

```crystal
key = keep(IO::Memory.new("hello"), "text/plain")
String.new(Azu::Storage.service.read(key)) # => "hello"
```

## See also

- [Storage](../../reference/api/storage.md)
- [Handle file uploads](handle-file-uploads.md)
