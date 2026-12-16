#!/usr/bin/env bash
# Puts the built site into a checkout of the branch GitHub Pages publishes.
#
#   website/deploy.sh <built site> <checkout of gh-pages>
#
# The first time, the checkout holds the 2021 MkDocs site: all of it moves to
# legacy/. After that the root is this site (marked by .azu-site): everything
# but legacy/ is replaced by the new build. It only changes files; the caller
# commits and pushes.
set -euo pipefail

site=${1:?usage: deploy.sh <built site> <pages checkout>}
pages=${2:?usage: deploy.sh <built site> <pages checkout>}
site=$(cd "$site" && pwd)

[ -f "$site/index.html" ] && [ -f "$site/.azu-site" ] || { echo "deploy: $site is not a built site (run node website/build.mjs)" >&2; exit 1; }
[ -d "$pages/.git" ] || [ -f "$pages/.git" ] || { echo "deploy: $pages is not a git checkout" >&2; exit 1; }
[ ! -e "$site/legacy" ] || { echo "deploy: the build must not contain legacy/" >&2; exit 1; }

cd "$pages"
if [ -f .azu-site ]; then
  find . -mindepth 1 -maxdepth 1 ! -name .git ! -name legacy -exec rm -rf {} +
elif [ -e legacy ]; then
  echo "deploy: legacy/ exists but the root is not this site; not touching the branch" >&2
  exit 1
else
  mkdir legacy
  find . -mindepth 1 -maxdepth 1 ! -name .git ! -name legacy ! -name .nojekyll -exec mv {} legacy/ \;
  echo "deploy: moved the previous site to legacy/"
fi
cp -a "$site"/. .
echo "deploy: $(cat .azu-site) is in place"
