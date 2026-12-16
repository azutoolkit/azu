# laravel

Laravel 13.48.0 served by Laravel Octane 2.28.0 on FrankenPHP 1.14.1 (Caddy 2.11.9), worker mode.

- **PHP**: the workers run the PHP 8.6.0 (ZTS) built into the pinned FrankenPHP binary, opcache on, JIT off (its
  defaults, no php.ini). Composer and `artisan` (caches, Octane's master process) use the host's `php` (8.3+).
- **Server**: `php artisan octane:start --server=frankenphp --workers=$BENCH_WORKERS` (default 1). Octane's own
  Caddyfile and defaults, including `--max-requests=500`: a worker is restarted, and the application booted
  again, after every 500 requests. Only the bind address is added (`config/octane.php`, Octane listens on all).
- **Middleware**: the default global stack and the default `web` group of a new Laravel app (cookie encryption,
  session, CSRF token, route bindings) on every route. Each response therefore carries three encrypted cookies.
- **Sessions**: `cookie` driver (`config/session.php`). The skeleton's `database` driver would write to the
  benchmark database; `cookie` needs no storage. It is the only setting changed for the benchmark besides
  `APP_ENV=production`, `APP_DEBUG=false`, the database path and a fixed dummy `APP_KEY` (`config/app.php`).
- **Production caches**: `config:cache` (again in the launcher: it holds `HOST` and `BENCH_DB`), `route:cache`, `view:cache`.
- **Template**: Blade (`resources/views/items.blade.php`), compiled once, rendered per request.
- **Data**: Eloquent model `Item` on PDO SQLite, queried per request (`Item::findOrFail`,
  `Item::orderBy('id')->limit(20)->get()`), serialised by `response()->json()`. PHP has no connection pool:
  each worker holds one connection, so `BENCH_DB_POOL` does not apply. Laravel's SQLite connector sends
  `PRAGMA foreign_keys = ON` when it connects (its default).
- **Routing**: 100 `/api/v1/resource<N>/{id}` controller routes registered in a loop, served from the route cache.
- **Logging**: Laravel's default file channel (`storage/logs/`), Caddy at WARN (Octane's production default);
  nothing is written per request.
- **Build**: `build.sh` needs `php` (8.3+, pdo_sqlite), `composer` 2 and `curl`; it installs `vendor/` from
  `composer.lock`, downloads the FrankenPHP binary (checksum pinned) to `bin/frankenphp` and writes `bin/laravel`.
