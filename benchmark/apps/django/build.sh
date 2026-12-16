#!/usr/bin/env bash
# Installs the pinned dependencies into .venv and writes the launcher bin/django.
set -euo pipefail
cd "$(dirname "$0")"

stamp=.venv/.requirements.sha256
want=$(sha256sum requirements.txt | cut -d' ' -f1)
if [ ! -x .venv/bin/python ] || [ "$(cat "$stamp" 2>/dev/null)" != "$want" ]; then
  rm -rf .venv
  python3 -m venv .venv
  .venv/bin/pip install --quiet --disable-pip-version-check --no-deps -r requirements.txt
  .venv/bin/pip check
  # Byte-compile now, so that the first start does not do it.
  .venv/bin/python -m compileall -q .venv/lib bench gunicorn.conf.py
  echo "$want" > "$stamp"
fi

mkdir -p bin
cat > bin/django <<'LAUNCHER'
#!/bin/sh
# Starts Gunicorn (the master process takes this pid) with the app's settings; works from any directory.
app=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
exec "$app/.venv/bin/python" -m gunicorn --chdir "$app" --config "$app/gunicorn.conf.py" bench.wsgi:application
LAUNCHER
chmod +x bin/django
