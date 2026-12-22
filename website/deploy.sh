#!/usr/bin/env bash
# Puts the built site (and the docs portal, when given) into a checkout of the branch GitHub Pages publishes.
#
#   website/deploy.sh <built site> <checkout of gh-pages> [<built portal>]
#
# Everything in the checkout is replaced: the site at the root (with the CNAME file the build wrote, which keeps
# the custom domain), the portal (website/portal/dist) in docs/. The
# checkout must already hold this site (marked by .azu-site), or be empty. It only changes files; the caller
# commits and pushes.
set -euo pipefail

site=${1:?usage: deploy.sh <built site> <pages checkout> [<built portal>]}
pages=${2:?usage: deploy.sh <built site> <pages checkout> [<built portal>]}
portal=${3:-}
site=$(cd "$site" && pwd)
if [ -n "$portal" ]; then
  portal=$(cd "$portal" && pwd)
  [ -f "$portal/index.html" ] || { echo "deploy: $portal is not a built portal (npm run build in website/portal)" >&2; exit 1; }
fi
[ ! -e "$site/docs" ] || { echo "deploy: the site must not contain docs/; the portal goes there" >&2; exit 1; }
[ -f "$site/index.html" ] && [ -f "$site/.azu-site" ] || { echo "deploy: $site is not a built site (run node website/build.mjs)" >&2; exit 1; }
[ -d "$pages/.git" ] || [ -f "$pages/.git" ] || { echo "deploy: $pages is not a git checkout" >&2; exit 1; }

cd "$pages"
if [ ! -f .azu-site ] && [ -n "$(find . -mindepth 1 -maxdepth 1 ! -name .git ! -name .nojekyll -print -quit)" ]; then
  echo "deploy: $pages holds something other than this site; not touching the branch" >&2
  exit 1
fi
find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
cp -a "$site"/. .
if [ -n "$portal" ]; then
  mkdir docs
  cp -a "$portal"/. docs/
  echo "deploy: the docs portal is in docs/"
fi
echo "deploy: $(cat .azu-site) is in place"
