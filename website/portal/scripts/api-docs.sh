#!/usr/bin/env bash
# crystal docs of each project's latest release tag, into dist/<slug>/crystal-docs/. A project that fails is reported (a
# warning on the workflow run) and gets a page that says so, so one broken release neither stops the deploy nor leaves
# the links to its API docs dead.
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

# <slug> <repo> [<tag>]: the page that stands in for API docs that did not build.
unavailable() {
  local slug=$1 repo=$2 tag=${3:-}
  echo "::warning title=API docs of $slug::crystal docs failed for $repo ${tag:-(no tag)}: its page says they are not available" >&2
  rm -rf "$dist/$slug/crystal-docs"
  mkdir -p "$dist/$slug/crystal-docs"
  cat >"$dist/$slug/crystal-docs/index.html" <<HTML
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<meta name="color-scheme" content="light dark">
<title>API docs not available: $repo</title>
<style>body{font:1rem/1.6 system-ui,sans-serif;max-width:40rem;margin:4rem auto;padding:0 1rem}</style>
<h1>The API docs of $repo ${tag} are not available</h1>
<p>They could not be generated for this release. They come back with the next release that builds.</p>
<ul>
<li><a href="../">Guides and reference</a></li>
<li><a href="https://github.com/azutoolkit/$repo/tree/${tag:-HEAD}/src">Source code, with its doc comments</a></li>
</ul>
</html>
HTML
}

for pair in azu:azu cql:cql joobq:joobq authly:authly session:session cli:azu_cli; do
  slug=${pair%%:*} repo=${pair#*:}
  tag=$(git -C "$sources/$repo" describe --tags --abbrev=0 2>/dev/null) || { echo "api-docs: $repo has no tag" >&2; unavailable "$slug" "$repo"; failed=1; continue; }
  tree="$work/$repo"
  git -C "$sources/$repo" worktree add -q --detach "$tree" "$tag" &&
    (cd "$tree" && shards install --skip-postinstall --skip-executables >/dev/null &&
      crystal docs $(entries "$repo") --project-version="${tag#v}" --source-refname="$tag" -o "$dist/$slug/crystal-docs") &&
    echo "api-docs: $slug $tag" || { echo "api-docs: $slug $tag failed" >&2; unavailable "$slug" "$repo" "$tag"; failed=1; }
  git -C "$sources/$repo" worktree remove --force "$tree" 2>/dev/null
done

rm -rf "$work"
exit $failed
