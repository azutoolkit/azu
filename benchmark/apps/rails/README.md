# rails

Ruby on Rails 8.1.4.1 (full stack, `ActionController::Base`) on Ruby 3.3.6, served by Puma 8.2.0.

- **Server**: Puma with Rails' generated settings: 3 threads per process (`RAILS_MAX_THREADS`), one process in
  single mode; `BENCH_WORKERS` above 1 starts that many cluster workers. MRI runs one thread at a time (GVL).
- **Stack**: the production middleware of `rails new` (21 entries: SSL, static files, request id, remote ip,
  logger, exceptions, cookies, cookie session, flash, CSP, conditional GET, ETag, ...). Every response gets the
  default security headers, `x-request-id`, `x-runtime` and an `etag`, which means an MD5 digest of each body.
  The controller keeps `allow_browser versions: :modern` and CSRF protection, as generated.
- **Not loaded** (as `rails new` with its `--skip-*` flags): Action Mailer, Active Job, Active Storage, Action
  Cable, Action Text, Action Mailbox, the asset pipeline, bootsnap. Their gems are installed with `rails`, unused.
- **Changed from the generated app**: log level `warn` instead of `info` (no request logging), a fixed dummy
  `secret_key_base` in `production.rb` instead of encrypted credentials, `layout false` on the controller (the
  page is the whole document). `assume_ssl`/`force_ssl` stay on as generated: HSTS header, no redirect.
- **Template**: an ERB view (Action View, compiled once, rendered and escaped per request).
- **Data**: Active Record on sqlite3 2.10.2 (bundled SQLite 3.54.1), `Item.find` and `Item.order(:id).limit(20)`
  (`SELECT "items".*`, model instances, `as_json`), pool of `BENCH_DB_POOL` (4). The adapter sets its usual
  pragmas on each new connection (foreign keys, WAL, synchronous normal, mmap, journal size limit, cache size).
- **JSON**: `render json:` (Active Support's encoder). **Routes**: 100 `get` calls in a loop in `config/routes.rb`.

`./build.sh` installs the gems of `Gemfile.lock` into `vendor/bundle` and writes `bin/rails`, which execs
`bundle exec puma -C config/puma.rb` with `RAILS_ENV=production`. Needs Ruby 3.3 with its headers, Bundler, a C
compiler and make (puma, nio4r, json and a few others build extensions; sqlite3 and nokogiri come precompiled).
