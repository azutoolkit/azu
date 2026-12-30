---
description: "Give a CQL model files with has_one_attached and has_many_attached: take an upload, show it, replace it, and list records without a query for each."
---

# Attach files to records

Name the files a model has, and azu keeps, replaces and deletes them together with the record.

## 1. Add the tables

Add the migration of [Storage records](../../reference/api/storage-records.md#tables), run `azu db:migrate`, and bind the schema:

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
```

## 2. Name the files

<!-- prelude -->
```crystal
class User
  include CQL::ActiveRecord::Model(Int64)
  include Azu::Storage::Attachments
  db_context AppDB, :users

  property name : String

  has_one_attached :avatar
  has_many_attached :documents

  def initialize(@name : String)
  end
end
```

The `users` table needs no column for them.

## 3. Take an upload

Save the record first. Check the size and type of the file as in [Handle file uploads](handle-file-uploads.md).

```crystal
def change_avatar(user : User, upload : Azu::Params::Multipart::File) : Nil
  user.avatar.attach(upload)
end

def import(user : User, path : String) : Nil
  File.open(path) { |file| user.documents.attach(file, filename: File.basename(path)) }
end
```

To have the browser send large files to the bucket itself, see [Upload straight to the storage service](upload-directly.md).

A new `avatar` takes the place of the one before, whose file is deleted. A new document is added to the others.

## 4. Show it

```crystal
def avatar_address(user : User) : String?
  user.avatar.redirect_path if user.avatar.attached?
end
```

This needs `Azu::Storage.app` in your routes: see [Serve kept files](serve-files.md).

## 5. List many records

Read all their files in two queries, instead of two for each record:

```crystal
users = User.where { name.like("A%") }.all
User.preload_attachments(users)
users.each { |user| puts user.avatar.blob?.try(&.filename) }
```

## 6. Take files away

```crystal
def clean(user : User, document_id : Int64) : Nil
  user.avatar.purge
  user.documents.purge(document_id)
  user.delete!
end
```

`user.delete!` takes its files along. To have a job delete them, see [Delete and copy files in jobs](storage-jobs.md). `User.delete!(id)` and `delete_all` run no callbacks, so they leave the files.
