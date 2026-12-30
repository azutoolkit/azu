---
description: "Delete and mirror kept files in JoobQ jobs with azu/storage/joobq, and sweep up the uploads nothing was ever attached to."
---

# Delete and copy files in jobs

A provider can be slow, or not answer. `azu/storage/joobq` moves the work on its files out of the request, and tries again
what failed.

## 1. Add the queues

Require it before the models that use it:

<!-- prelude -->
```crystal
require "azu"
require "azu/storage/cql"
require "azu/joobq"
require "azu/storage/joobq"

JoobQ.configure do
  queue Azu::CONFIG.storage.purge_queue, 2, Azu::Storage::PurgeJob
  queue Azu::CONFIG.storage.mirror_queue, 2, Azu::Storage::MirrorJob
  scheduler { every 1.day, Azu::Storage::SweepJob }
end
Azu::Jobs.install
```

The queues are called `storage_purge` and `storage_mirror`. Leave out the second when you have no mirror.

## 2. Delete later

<!-- prelude -->
```crystal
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

  property name : String

  has_one_attached :avatar, dependent: :purge_later

  def initialize(@name : String)
  end
end
```

A replaced avatar, and the avatar of a deleted user, now go in a job. It is queued when the transaction commits. You can also
ask for it yourself:

```crystal
def forget_avatar(user : User) : Nil
  user.avatar.purge_later
end
```

## 3. Sweep up

An upload whose form was never sent leaves a blob nothing is attached to. `SweepJob` deletes those older than two days. To
wait longer, use `every 1.day, Azu::Storage::SweepJob, older_than_hours: 168`. Without JoobQ, do it from a script:

```crystal
Azu::Storage::Blob.each_unattached(older_than: 2.days) { |blob| blob.purge }
```

If you keep blobs on purpose without attaching them, do not schedule the sweep: it would delete them.

## 4. Copy to a mirror later

```crystal
def mirrored(primary : Azu::Storage::Service, copy : Azu::Storage::Service) : Azu::Storage::Service::Mirror
  Azu::Storage::Service::Mirror.new(primary, [copy]).sync_later
end

Azu::CONFIG.storage.service = mirrored(Azu::Storage::Service::Disk.new("storage"), Azu::Storage::Service::Disk.new("copy"))
```

An upload then waits for the primary only. The worker has to have the same `config.storage`.

## 5. Analyze later

`analyze_later` has a job read the size, duration or page count of a file: see [Preview PDFs and videos](preview-files.md#2-read-what-a-file-is).

```crystal
JoobQ.configure do
  queue Azu::CONFIG.storage.analyze_queue, 1, Azu::Storage::AnalyzeJob # "storage_analyze"
end

def change_avatar(user : User, io : IO) : Nil
  user.avatar.attach(io, "me.png")
  user.avatar.blob.analyze_later
end
```

The programs have to be installed where the worker runs.

## When something fails

- The provider refuses or does not answer: JoobQ tries the job again, also when the row is gone by then.
- The job cannot be queued, because Redis is down: a blob waits for the next sweep, and a mirror gets its copy right away.
- Too many programs run at once: JoobQ tries the analysis again. A file that cannot be read is marked `analyzed` and not tried again.
- A record was given the blob in the meantime: the job leaves it alone.
