#!/usr/bin/env bash
# Installs the pinned dependencies into .venv and writes the launcher bin/fastapi.
set -euo pipefail
cd "$(dirname "$0")"

PYTHON="${PYTHON:-python3.13}"
stamp=.venv/.requirements.sha256
want="$("$PYTHON" --version) $(sha256sum < requirements.txt)"
if [ ! -x .venv/bin/python ] || [ "$(cat "$stamp" 2>/dev/null)" != "$want" ]; then
  rm -rf .venv
  "$PYTHON" -m venv .venv
  .venv/bin/pip install --quiet --disable-pip-version-check --no-deps -r requirements.txt
  .venv/bin/python -m compileall -q main.py .venv/lib >/dev/null
  echo "$want" > "$stamp"
fi

mkdir -p bin
cat > bin/fastapi <<'LAUNCHER'
#!/usr/bin/env bash
# Uvicorn as FastAPI's deployment docs run it; with one worker this process is the server itself.
set -euo pipefail
app_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec "$app_dir/.venv/bin/python" -m uvicorn main:app --app-dir "$app_dir" \
  --host "${HOST:-127.0.0.1}" --port "${PORT:-3000}" --workers "${BENCH_WORKERS:-1}" \
  --no-access-log --log-level warning
LAUNCHER
chmod +x bin/fastapi
