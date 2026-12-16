# gin

Gin for the cross-language comparison (contract: `benchmark/driver/contract.mjs`).

- **Versions**: Gin 1.11.0 on Go 1.24.7 (`go.mod`/`go.sum` pin everything). Gin 1.12.0 exists but requires
  Go 1.25; `build.sh` sets `GOTOOLCHAIN=local` so the installed Go is what compiles and runs the app.
- **Server**: Go's `net/http` server as started by `router.Run` (HTTP/1.1 keep-alive, one goroutine per
  connection). `GOMAXPROCS` is not set: the runtime uses the CPUs it detects (one in the measured run).
- **Stack**: `gin.SetMode(gin.ReleaseMode)`, `gin.New()` + `gin.Recovery()`. That is `gin.Default()` without its
  request logger (suite rule: default stack, request logging off). Recovery (a deferred `recover` per request)
  stays on.
- **Routing**: 100 routes `GET /api/v1/resource<N>/:id` registered in a loop in Gin's radix tree.
- **JSON**: `c.JSON` with structs (Gin's default encoder, `encoding/json`). **Plaintext**: `c.String`.
- **Template**: Go `html/template`, `templates/items.tmpl` parsed once at boot by `router.LoadHTMLFiles` (what
  release mode does) and executed per request by `c.HTML`; its contextual autoescaping escapes the names.
- **Data**: Gin has no data layer: standard `database/sql` with `github.com/mattn/go-sqlite3` 1.14.55 (cgo, bundles
  SQLite 3.55.0), raw SQL, no ORM. `SetMaxOpenConns` = `SetMaxIdleConns` = `BENCH_DB_POOL` (4);
  `QueryRowContext`/`QueryContext` with the request's context per request. `database/sql` prepares, runs and
  finalises the statement on every call (no statement cache), and opens connections lazily up to the pool size.
  No pragma is issued; the DSN is the plain file path.
- **Files**: the binary finds `templates/` and the default database from its own location (`os.Executable`), so
  it starts from any directory. Build needs a C compiler (`gcc`) for cgo.
