# The database driver the apps that call the database directly are built with: crystal-sqlite3, or crystal-pg
# with -Dbench_pg.
require "db"
{% if flag?(:bench_pg) %}
  require "pg"
{% else %}
  require "sqlite3"
{% end %}
