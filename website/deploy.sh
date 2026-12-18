#!/usr/bin/env bash
# Puts the built site (and the docs portal, when given) into a checkout of the branch GitHub Pages publishes.
#
#   website/deploy.sh <built site> <checkout of gh-pages> [<built portal>]
#
# The portal (website/portal/dist) goes to docs/; its _legacy/ redirect pages replace the HTML pages of legacy/.
# The first time, the checkout holds the 2021 MkDocs site: all of it moves to
# legacy/. After that the root is this site (marked by .azu-site): everything
# but legacy/ is replaced by the new build. It only changes files; the caller
# commits and pushes.
set -euo pipefail

site=${1:?usage: deploy.sh <built site> <pages checkout> [<built portal>]}
pages=${2:?usage: deploy.sh <built site> <pages checkout> [<built portal>]}
portal=${3:-}
site=$(cd "$site" && pwd)
if [ -n "$portal" ]; then
  portal=$(cd "$portal" && pwd)
  [ -f "$portal/index.html" ] && [ -d "$portal/_legacy" ] || { echo "deploy: $portal is not a built portal (npm run build in website/portal)" >&2; exit 1; }
fi
[ ! -e "$site/docs" ] || { echo "deploy: the site must not contain docs/; the portal goes there" >&2; exit 1; }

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
if [ -n "$portal" ]; then
  mkdir -p docs legacy
  cp -a "$portal"/. docs/
  cp -a docs/_legacy/. legacy/
  rm -rf docs/_legacy
  echo "deploy: the docs portal is in docs/, legacy/ redirects to it"
fi
echo "deploy: $(cat .azu-site) is in place"
