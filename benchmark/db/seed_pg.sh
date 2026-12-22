#!/usr/bin/env bash
# Creates the items table (1000 rows) in a PostgreSQL database for the DB scenarios of `scripts/bench.sh --postgres`.
# An existing benchmark table is kept unless BENCH_RESEED=1 (`--reseed`); another `items` table is refused.
# The same rows as seed.sh writes for SQLite; the columns are BIGINT so every driver reads them as Int64.
#   benchmark/db/seed_pg.sh [url]     (default: $BENCH_PG_URL, then postgres://bench:bench@127.0.0.1:5432/bench)
set -euo pipefail
url=${1:-${BENCH_PG_URL:-postgres://bench:bench@127.0.0.1:5432/bench}}
command -v psql >/dev/null || { echo "psql is required" >&2; exit 1; }
export PGCONNECT_TIMEOUT=${PGCONNECT_TIMEOUT:-10}
# An `items` table that is not the benchmark's is somebody's data: refuse rather than drop it.
state=$(psql "$url" -XAtq -v ON_ERROR_STOP=1 -c "SELECT CASE WHEN to_regclass('items') IS NULL THEN 'missing' WHEN (SELECT string_agg(column_name || ' ' || data_type, ',' ORDER BY ordinal_position) FROM information_schema.columns WHERE table_name = 'items' AND table_schema = current_schema()) = 'id bigint,name text,value bigint' THEN 'ours' ELSE 'foreign' END")
case "$state" in
  foreign) echo "the database has an items table that is not the benchmark's; use an empty database" >&2; exit 1 ;;
  ours) [ "${BENCH_RESEED:-0}" = 1 ] || { echo "items is already seeded (--reseed recreates it)" >&2; exit 0; } ;;
esac
psql "$url" -X -q -v ON_ERROR_STOP=1 <<'SQL'
DROP TABLE IF EXISTS items;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT NOT NULL, value BIGINT NOT NULL);
INSERT INTO items (id, name, value) SELECT n, 'item-' || n, n * 3 FROM generate_series(1, 1000) AS n;
ANALYZE items;
SQL
echo "$url" | sed -E 's#//([^:/@]+):[^@]*@#//\1:***@#'
