---
description: Show smaller copies of uploaded images, made when they are first asked for.
---

# Resize images

A photo from a phone has several megabytes; a list of people needs a few kilobytes of it. `variant` makes a smaller copy of an
attached image when it is first asked for, and keeps it.

## Prerequisites

- Files on your records: [Attach files to records](attach-files.md), with `Azu::Storage.app` mounted: [Serve files](serve-files.md)
- vips or ImageMagick where the app runs. With both, vips is used: it is faster and needs less memory

```bash
apt-get install -y libvips-tools   # Debian, Ubuntu; "vips-tools" on Alpine, "vips" with Homebrew
```

## 1. Ask for a variant

<!-- prelude -->
```crystal
require "azu"
require "azu/storage/cql"
require "azu/storage/variants"

AppDB = Azu::CQL.schema do
  table :users do
    primary :id, Int64
    text :name
  end
end
Azu::Storage.bind(AppDB)

class User
  include CQL::ActiveRecord::Model(Int64)
  include Azu::Storage::Attachments
  db_context AppDB, :users

  property id : Int64?
  property name : String

  has_one_attached :avatar

  def initialize(@name : String)
  end
end
```

```crystal
def thumbnail(user : User) : String?
  user.avatar.variant(resize_to_limit: {200, 200}, format: :webp).redirect_path if user.avatar.attached?
end
```

Print the path in an `<img src="...">`. Nothing is made until a browser asks for it. The path is signed and holds the size, so a visitor cannot
ask for another one. There is no migration to write: `azu_storage_variant_records` has the variants.

| Option | What it does |
|---|---|
| `resize_to_limit: {width, height}` | fits inside, and is never made larger |
| `resize_to_fill: {width, height}` | has exactly this size; what is too much is cut off around the middle |
| `format: :jpeg`, `:png` or `:webp` | without it JPEG, PNG and WebP stay what they are, HEIC and AVIF become JPEG, and GIF becomes PNG |
| `quality: 1..100` | for JPEG and WebP |

A variant is upright, has the first frame of an animation, and has no metadata: a photo can say where it was taken. The original keeps its own.

For a CDN in front of the app use `proxy_path` in place of `redirect_path`, as with [any file](serve-files.md).

## 2. Make it before somebody waits

`processed` makes the variant now and gives its blob. Call it in a job after the upload:

```crystal
def prepare(user : User) : Nil
  user.avatar.variant(resize_to_limit: {200, 200}, format: :webp).processed
rescue Azu::Storage::Transformer::Unprocessable
  user.avatar.purge # no image after all
end
```

## 3. Set the limits

A small file can be an image with very many pixels, made to use up your memory. These are the limits and their defaults:

```crystal
Azu::CONFIG.storage.tap do |storage|
  storage.max_image_pixels = 50_000_000_i64
  storage.max_image_bytes = 100_i64 * 1024 * 1024
  storage.command = Azu::Storage::Command.new(limit: 2) # programs at the same time
  storage.command.timeout = 30.seconds
end
```

| What happens | The address answers | `processed` raises |
|---|---|---|
| The file is no JPEG, PNG, GIF, WebP, HEIC or AVIF, is broken, over a limit, or takes too long | `422` | `Transformer::Unprocessable` |
| As many programs run as may, and none ends within 5 seconds (`command.patience`) | `503` with `Retry-After` | `Command::Busy` |
| Neither vips nor ImageMagick is installed | `500`, and the log says what to install | `Command::Missing` |

The first bytes of a file say what it is, not its name. SVG is refused, and so are PDFs and videos without [`azu/storage/previews`](preview-files.md).

## What to know

- Whether HEIC and AVIF can be read depends on how vips or ImageMagick was built.
- ImageMagick drops the color profile, so photos with a wide range of colors look a little different. vips converts them.
- Variants go when their image is deleted.
- A `Storage::Transformer` of your own, set as `config.storage.transformer`, can use another program or a service.
