#!/usr/bin/env bash
# crystal docs of each project's latest release tag, into dist/<slug>/crystal-docs/. A project that fails is reported and
# skipped (its sidebar link then 404s until the next run), so one broken release does not stop the deploy.
#   scripts/api-docs.sh <sources>   (the directory holding the repositories, with tags fetched)
set -uo pipefail

sources=$(cd "${1:?usage: api-docs.sh <sources>}" && pwd)
dist=$(cd "$(dirname "$0")/.." && pwd)/dist
work=$(mktemp -d)
failed=0

# Entry files a release may have besides src/<shard name>.cr: code that the shard's own require does not load.
# JoobQ Pro is one (require "joobq/pro", in the shard from 0.9.0).
extra_entries() {
  case "$1" in
    joobq) echo src/pro.cr ;;
  esac
}

# Run in the release's tree: the shard's main file, then each extra entry that this release has.
entries() {
  echo "src/$(sed -n 's/^name: *//p' shard.yml | head -1).cr"
  for extra in $(extra_entries "$1"); do
    if [ -f "$extra" ]; then echo "$extra"; fi
  done
}

for pair in azu:azu cql:cql joobq:joobq authly:authly session:session cli:azu_cli; do
  slug=${pair%%:*} repo=${pair#*:}
  tag=$(git -C "$sources/$repo" describe --tags --abbrev=0 2>/dev/null) || { echo "api-docs: $repo has no tag" >&2; failed=1; continue; }
  tree="$work/$repo"
  git -C "$sources/$repo" worktree add -q --detach "$tree" "$tag" &&
    (cd "$tree" && shards install --skip-postinstall --skip-executables >/dev/null &&
      crystal docs $(entries "$repo") --project-version="${tag#v}" --source-refname="$tag" -o "$dist/$slug/crystal-docs") &&
    echo "api-docs: $slug $tag" || { echo "api-docs: $slug $tag failed" >&2; failed=1; }
  git -C "$sources/$repo" worktree remove --force "$tree" 2>/dev/null
done

rm -rf "$work"
exit $failed
