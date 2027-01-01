# The file that `require "azu/dev/remote"` means in an app. Of a shard, Crystal finds a directory's main file by the short
# name for the first level only: `azu/dev` is `azu/dev/dev.cr`, but `azu/dev/remote` is never `azu/dev/remote/remote.cr`.
require "./remote/remote"
