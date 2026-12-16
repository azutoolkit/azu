# fastapi

FastAPI 0.168.1 (Starlette 1.10.0, Pydantic 2.14.4) on CPython 3.13, every package pinned in `requirements.txt`
(a `pip freeze` of `fastapi`, `uvicorn[standard]`, `sqlalchemy`, `jinja2`); `build.sh` installs it into `.venv/`.

- **Server**: Uvicorn 0.58.0 with the `standard` extras (uvloop 0.24.0, httptools 0.9.0), as FastAPI's deployment
  docs recommend: `--workers $BENCH_WORKERS` (default 1, then the launcher's process is the server itself),
  `--no-access-log --log-level warning`. Uvicorn adds `Date` and `Server` headers (its default).
- **Middleware**: `FastAPI()` as is, i.e. Starlette's error and exception middleware and FastAPI's
  `AsyncExitStack` one. Nothing added or removed; `/docs` and `/openapi.json` stay registered.
- **Handlers**: `async def` returning dicts through a Pydantic `response_model` (validation and serialisation per
  request) for `/json` and the 100 routes (registered in a loop with `add_api_route`); `PlainTextResponse`.
- **Template**: Jinja2 3.1.6 through `fastapi.templating.Jinja2Templates` (autoescape on, compiled template cached
  by the environment, rendered per request).
- **Database**: SQLAlchemy 2.1.10 ORM on the standard library `sqlite3` driver, `QueuePool` of `BENCH_DB_POOL` (4)
  connections, no overflow. Sync sessions in `def` path operations, which FastAPI runs in its thread pool
  (40 threads, AnyIO's default); `session.get(Item, id)` and `select(Item).order_by(Item.id).limit(20)`, rows
  serialised through a Pydantic `response_model`.

To judge fairness: the session is opened with `with Session(engine)` inside the path operation (the SQLModel
tutorial's first FastAPI chapters), not with the `Depends(get_session)` of its later chapters. The dependency
shape keeps the connection until the response is sent, and with 4 connections for 40 threads it deadlocks at 64
concurrent connections (measured here). The database scenarios pay a thread hand-off per request, twice (the
call and the serialisation); the others run on the event loop. `/db/item/abc` answers 422 (FastAPI's validation).
