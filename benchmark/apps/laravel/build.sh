#!/usr/bin/env bash
# Installs the pinned dependencies into vendor/, downloads the pinned FrankenPHP binary into bin/, warms Laravel's
# production caches and writes the launcher bin/laravel. Re-runnable: nothing is downloaded twice.
set -euo pipefail
cd "$(dirname "$0")"

FRANKENPHP_VERSION=1.14.1
case "$(uname -m)" in
  x86_64) FRANKENPHP_ASSET=frankenphp-linux-x86_64-gnu
          FRANKENPHP_SHA256=89b3c68c1114e0a6ece414427a472c414decae5f78a27557ff603662933c14d5 ;;
  *) echo "build.sh: no pinned FrankenPHP checksum for $(uname -m)" >&2; exit 1 ;;
esac

export COMPOSER_ALLOW_SUPERUSER=1
mkdir -p bin bootstrap/cache storage/app storage/logs storage/framework/{cache,sessions,views}

if [ ! -f vendor/.installed ] || [ composer.lock -nt vendor/.installed ]; then
  composer install --no-dev --optimize-autoloader --no-interaction --no-progress
  touch vendor/.installed
fi

if ! echo "$FRANKENPHP_SHA256  bin/frankenphp" | sha256sum --check --status 2>/dev/null; then
  curl -fsSL -o bin/frankenphp.part \
    "https://github.com/php/frankenphp/releases/download/v$FRANKENPHP_VERSION/$FRANKENPHP_ASSET"
  echo "$FRANKENPHP_SHA256  bin/frankenphp.part" | sha256sum --check --status
  chmod +x bin/frankenphp.part
  mv bin/frankenphp.part bin/frankenphp
fi

# Production caches (the launcher rebuilds the config cache, because it holds the values of HOST and BENCH_DB).
php artisan config:cache --quiet
php artisan route:cache --quiet
php artisan view:cache --quiet

cat > bin/laravel <<'LAUNCHER'
#!/usr/bin/env bash
# Laravel Octane on FrankenPHP. `php artisan octane:start` is Octane's master process: it starts bin/frankenphp,
# relays its log and stops it on SIGTERM.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
export PATH="$PWD/bin:$PATH"
export HOST="${HOST:-127.0.0.1}" PORT="${PORT:-3000}"
# The config cache freezes env(): rebuild it with this run's HOST and BENCH_DB, as a container entrypoint does.
php artisan config:cache --quiet
exec php artisan octane:start --server=frankenphp --host="$HOST" --port="$PORT" \
  --admin-port="$((PORT + 20000))" --workers="${BENCH_WORKERS:-1}" --no-interaction
LAUNCHER
chmod +x bin/laravel
