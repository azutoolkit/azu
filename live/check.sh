#!/usr/bin/env bash
# Checks azu/ai and the assistant against a real model, in the library and through a running server.
#
#     AI_API_KEY=... live/check.sh          (Claude; needs crystal and redis-server)
#
# It never prints the key. The report is also in live/out/report.txt. Ends with 0 when all passed, 1 when something
# failed, 2 when it could not be checked (no key, a refused key, no network).
set -uo pipefail
cd "$(dirname "$0")/.."
out=live/out
rm -rf "$out" && mkdir -p "$out"
if [ -z "${AI_API_KEY:-}" ]; then echo "AI_API_KEY is not set: nothing was checked."; exit 2; fi
command -v redis-server >/dev/null || { echo "redis-server is not installed (apt-get install redis-server): nothing was checked."; exit 2; }
[ -d lib/schema ] || env -u AI_API_KEY shards install --without-development >"$out/shards.log" 2>&1 || { tail "$out/shards.log"; exit 2; }
command -v ld.lld >/dev/null && export CC="${CC:-cc -fuse-ld=lld}"
# In a test environment azu asks no model at all.
export CRYSTAL_ENV=development REDIS_HOST=127.0.0.1 REDIS_PORT=6399
unset REDIS_URL REDIS_PASS

# A Redis of its own: the server checks empty it.
redis-server --port "$REDIS_PORT" --bind 127.0.0.1 --save '' --appendonly no >"$out/redis.log" 2>&1 & redis=$!
trap 'kill "$redis" 2>/dev/null' EXIT
sleep 1
kill -0 "$redis" 2>/dev/null || { echo "Redis did not start:"; cat "$out/redis.log"; exit 2; }

# The key is not needed to build.
build() { env -u AI_API_KEY crystal build "$1" -o "$2" >"$2.build" 2>&1 || { echo "$1 does not build:"; tail -30 "$2.build"; exit 1; }; }
echo "building..."
build live/library.cr "$out/library" & library=$!
build playground/agentic_app/app.cr "$out/expenses" & expenses=$!
build live/server.cr "$out/server" && wait "$library" && wait "$expenses" || exit 1

{
  echo "azu $(sed -n "s/^version: //p" shard.yml), commit $(git rev-parse --short HEAD 2>/dev/null), $(date -u +%F)"
  "$out/library" 2>"$out/library.log"; library=$?
  if [ "$library" = 2 ]; then result=2; else
    "$out/server" "$out/expenses" "$out" 2>"$out/checks.log"; result=$?
    [ "$library" = 0 ] || result=1
  fi
  if grep -rqF -f <(printf '%s\n' "$AI_API_KEY") --include='*.log' --include='*.txt' "$out"; then
    echo "FAIL  the key was found in the output, in:"; grep -rlF -f <(printf '%s\n' "$AI_API_KEY") --include='*.log' --include='*.txt' "$out"; result=1
  else echo "PASS  the key is in no log"; fi
  echo "$result" >"$out/result"
} 2>&1 | tee "$out/report.txt"
result=$(cat "$out/result")
case "$result" in 0) echo "ALL PASSED";; 1) echo "SOMETHING FAILED, see above and $out/";; *) echo "COULD NOT BE CHECKED";; esac
exit "$result"
