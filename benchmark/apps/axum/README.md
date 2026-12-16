# axum

Axum 0.8.9 (hyper 1.13.1, matchit 0.8.4 router) on Tokio 1.54.2, Rust 1.97.0, edition 2024.

- **Build:** `cargo build --release --locked` with Cargo's default release profile: no LTO, no `codegen-units`
  or `target-cpu` tuning, the system allocator. Versions are exact in `Cargo.toml`; `Cargo.lock` is committed.
- **Server:** `axum::serve` on `HOST:PORT`, `#[tokio::main]` multi-thread runtime at its defaults: one worker
  thread per CPU it detects, so one when the run pins the process to one core. One process, no `BENCH_WORKERS`.
- **Middleware:** none. Axum has no default middleware and the app adds no tower layer: a plain `axum::Router`.
  The frameworks it is compared with pay for their default stacks; Axum's default is an empty one.
- **Routes:** the 100 `/api/v1/resource<N>/{id}` routes are registered one by one in a loop.
- **JSON:** `axum::Json` over serde structs (serde_json 1.0.157), serialised per request.
- **Template:** minijinja 3.1.0, parsed once at boot from `templates/items.html` (embedded with `include_str!`),
  rendered per request with its HTML auto-escaping. It is an interpreting engine. Askama 0.16.1, the compiled
  engine most Axum apps use, was tried first and is not used because its escaper writes `&#38;` `&#60;` `&#62;`
  where the contract wants `&amp;` `&lt;` `&gt;`, and it has no setting for that short of a hand-written escaper.
  A compiled template would be faster than what is measured here.
- **Data:** sqlx 0.9.1 (bundled SQLite, libsqlite3-sys 0.40.0), `SqlitePool` with `BENCH_DB_POOL` (default 4)
  connections as both minimum and maximum, runtime-checked `query_as` into a `FromRow` struct (raw SQL, no ORM).
  sqlx runs every SQLite connection on a thread of its own and the async handlers talk to it over a channel, so
  the process has those threads beside the Tokio worker. Connection defaults are untouched: sqlx sends
  `PRAGMA foreign_keys = ON` on connect, sets a 5 s busy timeout and caches up to 100 prepared statements per
  connection; the app sets no journal mode or other pragma and does not create the file.
- **Logging:** none (no tracing layer, nothing printed).
