---
description: "Azu::Storage::Blob and Attachment: rows that say what a kept file is called, what it is, and which record it belongs to, with the migration for their tables."
---

# Storage records

`require "azu/storage/cql"` keeps a row for every file: its name, type, size and checksum, the service that has it, and the
records it belongs to. It loads [`azu/storage`](storage.md) and the [CQL bridge](cql-bridge.md).

## Tables

Add this migration, `src/db/migrations/20270101000000_create_azu_storage.cr`, and run `azu db:migrate`:

<!-- prelude -->
```crystal
require "azu"
require "azu/storage/cql"

class CreateAzuStorage < CQL::Migration(20270101000000_i64)
  def change
    create_table :azu_storage_blobs do
      primary :id, Int64, auto_increment: true
      varchar :key, size: 64
      varchar :filename, size: 255
      varchar :content_type, size: 255
      json :metadata
      varchar :service_name, size: 64
      bigint :byte_size
      varchar :checksum, size: 64
      timestamp :created_at
      index :key, unique: true
    end

    create_table :azu_storage_attachments do
      primary :id, Int64, auto_increment: true
      varchar :name, size: 64
      varchar :record_type, size: 255
      varchar :record_id, size: 64
      bigint :blob_id
      timestamp :created_at
      foreign_key :blob_id, references: :azu_storage_blobs
      index [:record_type, :record_id, :name, :blob_id], unique: true, name: "idx_azu_storage_attachments_uniqueness"
      index :blob_id
    end

    create_table :azu_storage_variant_records do
      primary :id, Int64, auto_increment: true
      bigint :blob_id
      varchar :variation_digest, size: 64
      foreign_key :blob_id, references: :azu_storage_blobs
      index [:blob_id, :variation_digest], unique: true, name: "idx_azu_storage_variant_records_uniqueness"
    end
  end
end
```

`azu_storage_variant_records` has the [resized copies of images](../../how-to/file-handling/resize-images.md). Create it also when you make none: `purge` looks there.

Say which schema has the tables, once, where the app is configured and after the schema is loaded:

<!-- prelude -->
```crystal
AppDB = Azu::CQL.schema { }

Azu::Storage.bind(AppDB)
```

Without `bind` the first use raises `CQL::ActiveRecord::SchemaMappingError`.

## Example

```crystal
def keep(io : IO, filename : String) : Azu::Storage::Blob
  Azu::Storage::Blob.upload!(io, filename, metadata: JSON.parse(%({"source":"import"})))
end

def send(id : Int64, output : IO) : Nil
  Azu::Storage::Blob.find!(id).download { |chunk| output.write(chunk) }
end
```

## API

### `Azu::Storage::Blob`

A CQL model with `key`, `filename`, `content_type`, `metadata` (`JSON::Any`), `service_name`, `byte_size`, `checksum` and
`created_at`.

| Signature | Returns | Notes |
|---|---|---|
| `Blob.upload!(io, filename, content_type = nil, metadata = nil, service = Storage.service)` | `Blob` | keeps the content in chunks, measures it on the way, and writes the row |
| `signed_id(expires_in = 1.day)` | `String` | names the blob in a form, so that nobody can attach one they were not given |
| `Blob.find_signed?(signed_id)` | `Blob?` | `find_signed!` raises `NotFound` instead |
| `purge` | `Bool` | deletes the row, and the file once that is committed; `false` while a record has the blob |
| `purge_later` | `Bool` | has a job do that, queued with the commit; `false` when it could not be queued. With [`azu/storage/joobq`](../../how-to/file-handling/storage-jobs.md) |
| `Blob.each_unattached(older_than = 2.days, batch = 100, &)` | `Nil` | the blobs no record has, oldest first |
| `download(range = nil, &)` | `Nil` | as [`Service#download`](storage.md) |
| `read` | `Bytes` | the whole content, for a file known to be small |
| `redirect_path(disposition = "inline", expires_in = nil)` | `String` | a path of the app that goes on to the file; needs [`Azu::Storage.app`](../../how-to/file-handling/serve-files.md) |
| `proxy_path(disposition = "inline", expires_in = nil)` | `String` | a path of the app that gives the file itself; needs the same |
| `url(expires_in = 5.minutes, disposition = "attachment")` | `String` | a signed address of the provider, or for the disk a path of the app |
| `service` | `Service` | the service that has the file, by `service_name` |
| `variant(resize_to_limit, resize_to_fill, format, quality)` | `Variant` | an image made from this one; with `azu/storage/variants`, and of PDFs and videos with [`azu/storage/previews`](../../how-to/file-handling/preview-files.md) |
| `analyze` | `self` | adds `width`, `height`, `duration` or `pages` to `metadata`, and `analyzed`; with `azu/storage/analysis` |
| `analyzed?` | `Bool` | |
| `analyze_later` | `Bool` | has a job do that; with `azu/storage/joobq` |

- `filename` is what the visitor sent without directories and control characters, 255 characters at most. Escape it where you print it.
- `content_type` is what the visitor said, else what the name says, else `application/octet-stream`. Nobody checked the content.
- A file is found by the name of its service. When you move to another one, keep the old one with `config.storage.add`.

### `Azu::Storage::Variant`

With `require "azu/storage/variants"`, from `blob.variant(...)` or `record.avatar.variant(...)`: see
[Resize images](../../how-to/file-handling/resize-images.md).

| Signature | Returns | Notes |
|---|---|---|
| `processed` | `Blob` | makes it unless it is there; `Transformer::Unprocessable`, `Command::Busy` or `Command::Missing` when it cannot |
| `processed?` | `Blob?` | the blob if it was made |
| `redirect_path`, `proxy_path` | `String` | as those of a blob; the first request makes it |

### `Azu::Storage::Attachment`

Says that a record has a blob under a name: `name`, `record_type`, `record_id` (text, so any key fits) and `blob_id`.

| Signature | Returns | Notes |
|---|---|---|
| `Attachment.of(record_type, record_ids, name = nil)` | `Array(Attachment)` | the files of many records with their blobs, oldest first, in two queries |
| `blob` | `Blob` | |

### `Azu::Storage::Attachments`

Include it in a model, after `CQL::ActiveRecord::Model`.

| Signature | Returns | Notes |
|---|---|---|
| `has_one_attached :avatar, dependent: :purge` | | `record.avatar` is a `Storage::One`; what happens to the blob of a replaced file or a deleted record: `:purge`, `:purge_later` (with `azu/storage/joobq`) or `false`, which keeps it |
| `has_many_attached :documents, dependent: :purge` | | `record.documents` is a `Storage::Many` |
| `Model.preload_attachments(records)` | `Nil` | reads every file of these records in two queries |

`One` and `Many` have:

| Signature | Returns | Notes |
|---|---|---|
| `attach(io, filename, content_type = nil, metadata = nil)` | `Attachment` | the record must be saved |
| `attach(upload)` | `Attachment` | a file of a form, `Azu::Params::Multipart::File` |
| `attach(blob)` | `Attachment` | a blob that is kept already; several records can have it |
| `attach(signed_id)` | `Attachment` | a file the browser sent to the service itself; `NotFound` for a wrong or old id, and when the file never arrived |
| `attached?` | `Bool` | |
| `purge` | `Nil` | detaches, and deletes what no other record has |
| `purge_later` | `Nil` | detaches, and has a job delete; with `azu/storage/joobq` |
| `detach` | `Nil` | detaches and keeps the blobs |
| `reload` | `self` | asks the database again; a record remembers its files |

`One` also has `blob`, `blob?`, `attachment?`, `filename`, `content_type`, `byte_size`, `metadata`, `url`,
`redirect_path`, `proxy_path`, `download` and `read`. `blob` and those after `attachment?` raise `Storage::NotFound` when nothing is attached. `Many` is an
`Enumerable(Attachment)` with `size`, `empty?`, `blobs` and `purge(attachment_id)`.

`record_type` is the name of the class. When you rename the class, update the rows.

### Direct uploads

| Signature | Returns | Notes |
|---|---|---|
| `Azu::Storage.direct_upload!(request, max_size, content_types = nil, metadata = nil, expires_in = 5.minutes)` | `DirectUploadResponse` | writes the row and says where the browser sends the file; a `Response::ValidationError` (422) for a file over `max_size` bytes or of another type. `content_types` takes `image/png` and `image/*` |

- `Azu::Storage::DirectUploadRequest`, the request contract: `filename`, `byte_size`, `checksum` (as `Storage.checksum`) and `content_type`.
- `Azu::Storage::DirectUploadResponse`, the JSON answer: `signed_id`, and the `url` and `headers` of the `PUT`.

The request and its answer:

```json
{"filename": "me.png", "content_type": "image/png", "byte_size": 6, "checksum": "05mEggjai4CjBq8P1iuwPw=="}
```

```json
{"signed_id": "eyJ...", "url": "https://bucket.s3...", "headers": {"Content-Type": "image/png", "Content-MD5": "05mE..."}}
```

`checksum` is the MD5 of the content in Base64. The client then sends the file to `url` with a `PUT` and these `headers`; to a path
of the app also with the CSRF token. `azu_storage.js` does all of it; its types are in `js/azu-storage-global.d.ts`.

azu has no route for it. You write the endpoint, with its access rules:
[Upload straight to the storage service](../../how-to/file-handling/upload-directly.md).

## Transactions

- `attach` locks the record's row while it works, so of two files for one place the later one stays and the other is deleted.
- When the transaction around `upload!` rolls back, the file is deleted. When the row cannot be written, too.
- `purge` deletes the file after the commit. When it rolls back, both the row and the file stay.
- A process that is killed between the two steps leaves a file without a row. It costs space and nothing else.
- When the service cannot delete the file, the row is gone and CQL logs the failure. `purge_later` tries again.

## See also

- [Attach files to records](../../how-to/file-handling/attach-files.md)
- [Storage](storage.md)
- [Keep files on disk, S3 or Google Cloud Storage](../../how-to/file-handling/store-files.md)
