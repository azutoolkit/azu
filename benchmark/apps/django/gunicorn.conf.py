# Gunicorn settings for the benchmark. Everything not set here is Gunicorn's default.
import os

bind = "%s:%s" % (os.environ.get("HOST", "127.0.0.1"), os.environ.get("PORT", "3000"))
workers = int(os.environ.get("BENCH_WORKERS", "1"))

# Gunicorn's default worker, sync, answers one request per connection and closes it (no keep-alive).
# gthread is its worker that keeps connections open; threads stays at Gunicorn's default, 1.
worker_class = "gthread"

# No access log (Gunicorn's default) and only warnings and errors on stderr.
accesslog = None
loglevel = "warning"
