#!/usr/bin/env bash
# Creates the items table (1000 rows) in a PostgreSQL database for the DB scenarios of `scripts/bench.sh --postgres`.
# The same rows as seed.sh writes for SQLite; the columns are BIGINT so every driver reads them as Int64.
#   benchmark/db/seed_pg.sh [url]     (default: $BENCH_PG_URL, then postgres://bench:bench@127.0.0.1:5432/bench)
set -euo pipefail
url=${1:-${BENCH_PG_URL:-postgres://bench:bench@127.0.0.1:5432/bench}}
command -v psql >/dev/null || { echo "psql is required" >&2; exit 1; }
psql "$url" -X -q -v ON_ERROR_STOP=1 <<'SQL'
DROP TABLE IF EXISTS items;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT NOT NULL, value BIGINT NOT NULL);
INSERT INTO items (id, name, value) SELECT n, 'item-' || n, n * 3 FROM generate_series(1, 1000) AS n;
ANALYZE items;
SQL
echo "$url" | sed -E 's#//([^:/@]+):[^@]*@#//\1:***@#'
