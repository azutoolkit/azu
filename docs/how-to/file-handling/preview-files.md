---
description: Show an image of a PDF or a video, and read the size, duration or page count of kept files.
---

# Preview PDFs and videos

A list of documents is easier to read with a picture of each one. With `azu/storage/previews`, `variant` takes PDFs and videos
like photos: it shows the first page, or a frame one second after the start.

## Prerequisites

- Variants of images work: [Resize images](resize-images.md)
- Where the app runs, Poppler for PDFs and FFmpeg for videos

```bash
apt-get install -y poppler-utils ffmpeg
```

## 1. Ask for the image

<!-- prelude -->
```crystal
require "azu"
require "azu/storage/cql"
require "azu/storage/previews"
require "azu/storage/analysis"

AppDB = Azu::CQL.schema do
  table :documents do
    primary :id, Int64
    text :title
  end
end
Azu::Storage.bind(AppDB)

class Document
  include CQL::ActiveRecord::Model(Int64)
  include Azu::Storage::Attachments
  db_context AppDB, :documents

  property id : Int64?
  property title : String

  has_one_attached :file

  def initialize(@title : String)
  end
end
```

```crystal
def cover(document : Document) : String
  document.file.variant(resize_to_limit: {300, 300}).redirect_path
end
```

The image is made when a browser first asks for it, and kept, as with photos. Without a `format` it is a PNG of a PDF and a JPEG of a video.

A file nobody can make an image of answers `422`: a text, a PDF with a password, a broken video. To choose which files get an image, look at
`document.file.content_type` first.

## 2. Read what a file is

```crystal
def describe(document : Document) : String
  blob = document.file.blob
  blob.analyze unless blob.analyzed?
  "#{blob.metadata["pages"]?} pages, #{blob.metadata["duration"]?} seconds"
end
```

| Kind of file | What `metadata` gets | Program |
|---|---|---|
| JPEG, PNG, GIF, WebP, HEIC, AVIF | `width`, `height` as shown | vips or ImageMagick |
| MP4, QuickTime, WebM, Matroska | `width`, `height` as shown, `duration` in seconds | `ffprobe` |
| MP3, M4A, Ogg, WAV, FLAC | `duration` | `ffprobe` |
| PDF | `pages` | `pdfinfo` |

Each also gets `analyzed: true`, and so does a file that cannot be read. What you put into the metadata stays, unless it has one of these names.
Titles and other text inside a file are not read.

Nothing is analyzed until you ask. To have it done after the request, use `analyze_later`: see
[Delete and copy files in jobs](storage-jobs.md#5-analyze-later).

## 3. Set the limit

```crystal
Azu::CONFIG.storage.max_preview_bytes = 100_i64 * 1024 * 1024 # default: 500 MB
```

A larger PDF, video or sound gets no image, and only `analyzed`. The app fetches the whole file from the service for each new size of a video, so keep this low
when your files are far away. The time limit and the number of programs at once are those of [Resize images](resize-images.md#3-set-the-limits).

## What to know

- The first bytes of a file say what it is, not its name. Playlists are refused, because they can make FFmpeg open other files and addresses.
- For other kinds of files, write an `Azu::Storage::Previewer` and put it first: `Azu::CONFIG.storage.previewers.unshift(mine)`.
