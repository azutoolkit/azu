# django

Django 6.1.4 on CPython 3.13, served by Gunicorn 27.0.1 (WSGI). Dependencies are pinned exactly in
`requirements.txt` (Django, gunicorn, asgiref, sqlparse) and installed into `.venv/` by `build.sh`.

- **Server**: Gunicorn, `BENCH_WORKERS` worker processes (default 1), worker class `gthread` with Gunicorn's
  default of 1 thread, keep-alive 2 s and every other setting at its default (`gunicorn.conf.py`). Gunicorn's
  default worker, `sync`, closes the connection after every response (`Connection: close`), which the suite
  does not accept and which would make the load generator reconnect per request; `gthread` is Gunicorn's own
  worker that keeps connections open. Access log off, error log at `warning`. One thread: requests run one at a time.
- **Settings**: what `django-admin startproject` writes, with `DEBUG = False`, `ALLOWED_HOSTS` for
  127.0.0.1/localhost and a fixed dummy `SECRET_KEY`. The whole default middleware stack is on (Security,
  Session, Common, CsrfView, Authentication, Message, XFrameOptions) with the default `INSTALLED_APPS`.
  No request touches the session, so nothing is read from or written to a session table.
- **Templates**: Django template language with autoescaping, `bench/templates/items.html`, rendered per
  request through `render()`; with `DEBUG` off Django caches the compiled template (cached loader).
- **Data**: Django ORM on its `sqlite3` backend (Python's `sqlite3` module). `Item` is an unmanaged model on
  table `items`; no migration is run. `get_object_or_404(Item, pk=id)` and `Item.objects.order_by("id")[:20]`,
  each a query per request building model instances. Django has no pool for SQLite (`BENCH_DB_POOL` does not
  apply): each worker thread has one connection, kept open with `CONN_MAX_AGE = None` (persistent
  connections, as the deployment docs recommend; the default 0 would open a connection per request). On
  connect Django itself issues `PRAGMA foreign_keys = ON`.
- **JSON**: `JsonResponse` with compact separators (its default output has a space after `:` and `,`).
- **Routing**: `urls.py` appends 100 `path("api/v1/resourceN/<str:id>", ...)` entries in a loop; Django
  matches URL patterns in order, so the route's position in the list matters.
