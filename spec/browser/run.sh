#!/usr/bin/env bash
# Runs the browser tests: the security scenarios (CSRF, cross-origin POST, WebSocket origins, proxy trust), a real
# server restart, and the Spark client (reconnect, rehydration, queue, heartbeat; event delivery; hidden-tab idle,
# live region; compressed frames; patch engine), the direct uploads of azu/storage and the dev dashboard. CI runs it in .github/workflows/browser.yml.
#
#   spec/browser/run.sh
#
# Needs crystal, node and playwright with chromium (npm i playwright && npx playwright install
# chromium). Without them it prints SKIP and exits 0; SPARK_BROWSER_REQUIRED=1 makes that a failure.
# The apps are compiled once, before the first test: playground/spark_demo/app.cr, playground/example_app.cr and
# spec/browser/broken_playground.cr (the playground without one CSRF check, for the negative controls) and
# spec/browser/storage_app.cr, spec/browser/cql_app.cr, spec/browser/tools_app.cr, and the playground once more with performance monitoring (it is a build option). Override how
# one starts with SPARK_SERVER_CMD, PLAYGROUND_SERVER_CMD, BROKEN_PLAYGROUND_SERVER_CMD, STORAGE_SERVER_CMD, CQL_SERVER_CMD, TOOLS_SERVER_CMD or
# MONITORED_PLAYGROUND_SERVER_CMD: the command gets PORT, HOST
# and the settings of the scenario (SPARK_HEARTBEAT_INTERVAL, TRUSTED_PROXIES, ...) in its environment; a docker
# wrapper must forward them, and should stop its container when the command ends: the test kills only its own process
# group. CHROMIUM_PATH overrides the browser and PLAYWRIGHT_MODULE the module. It is not part of `crystal spec`.
set -euo pipefail
cd "$(dirname "$0")/../.."
skip() {
  echo "SKIP browser tests: $1"
  [ "${SPARK_BROWSER_REQUIRED:-}" = 1 ] && exit 1 || exit 0
}
command -v node >/dev/null || skip "node is not installed"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# app VARIABLE SOURCE: compiles SOURCE and names its binary in VARIABLE, unless VARIABLE says how to start the app.
app() {
  [ -z "${!1:-}" ] || return 0
  command -v crystal >/dev/null || skip "crystal is not installed"
  crystal build "$2" -o "$work/$1"
  export "$1=exec $work/$1"
}
app SPARK_SERVER_CMD playground/spark_demo/app.cr
app PLAYGROUND_SERVER_CMD playground/example_app.cr
app BROKEN_PLAYGROUND_SERVER_CMD spec/browser/broken_playground.cr
app STORAGE_SERVER_CMD spec/browser/storage_app.cr
app CQL_SERVER_CMD spec/browser/cql_app.cr
app TOOLS_SERVER_CMD spec/browser/tools_app.cr
PERFORMANCE_MONITORING=true app MONITORED_PLAYGROUND_SERVER_CMD playground/example_app.cr

# Every script runs also when one fails, so that one run reports them all.
failed=0
for test in security spark_restart spark_reconnect spark_delivery spark_idle spark_compress spark_patch storage_upload dev_dashboard sql_editor cql_editor dashboard_tools; do
  echo "== $test"
  node "spec/browser/$test.cjs" || failed=1
done
exit "$failed"
