---
description: "Let the browser send a file straight to S3, Google Cloud Storage or the disk with Azu::Storage.direct_upload!, and attach it to a record by its signed id."
---

# Upload straight to the storage service

A file in a form goes through your app on its way to the bucket. With a direct upload the browser sends it to the bucket itself,
and the form only carries a signed id. Your app answers a short request before and one after.

1. The browser describes the file to an endpoint of yours: name, type, size and checksum.
2. The endpoint says where to send it, and the browser sends it there with `PUT`.
3. The form sends the signed id, and you attach the file.

## 1. Write the endpoint

There is none until you write it: who may upload is for your app to say. Give it the access rules of any other endpoint.

<!-- prelude -->
```crystal
require "azu"
require "azu/storage/cql"

AppDB = Azu::CQL.schema do
  table :users do
    primary :id, Int64
    text :name
  end
end
Azu::Storage.bind(AppDB)

struct DirectUploadEndpoint
  include Azu::Endpoint(Azu::Storage::DirectUploadRequest, Azu::Storage::DirectUploadResponse)

  post "/direct_uploads"
  require_role :member

  def call : Azu::Storage::DirectUploadResponse
    status 201
    Azu::Storage.direct_upload!(direct_upload_request, max_size: 20 * 1024 * 1024, content_types: ["image/*", "application/pdf"])
  end
end
```

A file that is too big, or of another type, is a 422. Put a limit on how often one person may ask, with
[`Azu::Handler::Throttle`](../../reference/handlers/built-in.md#handlerthrottle): each request writes a row.

## 2. Mark the file field

Mount [`Azu::Storage.app`](serve-files.md): it serves the script that uploads the files.

```html
<script src="/files/azu_storage.js" defer></script>

<form action="/profile" method="post">
  <!-- csrf_tag() -->
  <input type="file" name="avatar" data-direct-upload="/direct_uploads">
  <button>Save</button>
</form>
```

When the form is submitted, the script uploads the files first. It then sends the form with the signed id of each file in place
of the file, under the same name. With `multiple` there is one value for each file: read them with an `Array(String)` in your
request contract. A form that Spark handles works the same way: its event gets the ids.

The CSRF token comes from the form's `csrf_tag()` or the page's `csrf_metatag()`. Only your app gets it, never the bucket.

### Show the progress

The field fires events, which bubble:

| Event | `detail` |
|---|---|
| `azu-upload:start` | `file` |
| `azu-upload:progress` | `file`, `loaded` and `total` in bytes |
| `azu-upload:done` | `file`, `signedId` |
| `azu-upload:error` | `file`, `error`: its `message`, the `status` of the answer, and the `body` when your endpoint refused |

```javascript
document.addEventListener("azu-upload:progress", (event) => {
  document.querySelector("progress").value = event.detail.loaded / event.detail.total;
});
document.addEventListener("azu-upload:error", (event) => {
  event.preventDefault(); // no alert
  document.querySelector("#problem").textContent = event.detail.error.message;
});
```

When an upload fails the form is not sent, and the person can try again: files that arrived are not sent twice. While files are on their way
the form has `aria-busy="true"`.

### Without a form

```javascript
const signedId = await AzuStorage.upload(file, { url: "/direct_uploads", onProgress: (loaded, total) => {} });
```

To write a client of your own, see [what it sends](../../reference/api/storage-records.md#direct-uploads).

The address is good for five minutes, and for this one file: another size, type or content is refused. Pass `expires_in:` to
`direct_upload!` to change the time.

## 3. Attach it

```crystal
class User
  include CQL::ActiveRecord::Model(Int64)
  include Azu::Storage::Attachments
  db_context AppDB, :users

  property name : String

  has_one_attached :avatar

  def initialize(@name : String)
  end
end

def change_avatar(user : User, signed_id : String) : Bool
  user.avatar.attach(signed_id)
  true
rescue Azu::Storage::NotFound
  false
end
```

`NotFound` means that the id is wrong or older than a day, or that the file never arrived.

## 4. Let the browser reach the bucket

A bucket refuses a page of another origin until its CORS rules allow it. For S3 and R2:

```json
[{"AllowedOrigins": ["https://app.example"], "AllowedMethods": ["PUT"], "AllowedHeaders": ["Content-Type", "Content-MD5"], "MaxAgeSeconds": 3600}]
```

Google Cloud Storage also needs `X-Goog-Content-Length-Range` in `responseHeader`. If your pages have a `Content-Security-Policy`, add the bucket to
`connect-src`.

With the disk the file goes to your app after all, but not through a form: mount [`Azu::Storage.app`](serve-files.md), which takes it at
a signed path and writes it as it arrives.

## What to know

- The type is what the browser says, and nobody looked inside the file. To check it, read the start of the file before you
  attach it: see [Validate file types](validate-file-types.md).
- A file whose form is never sent stays, without a record. `Azu::Storage::SweepJob` deletes it after two days: see
  [Delete and copy files in jobs](storage-jobs.md).
- Whoever has a signed id can attach the file. Give it to nobody but the person who uploaded it.
- With a `Service::Mirror` the file goes to the first service. The others get it when it is attached.
