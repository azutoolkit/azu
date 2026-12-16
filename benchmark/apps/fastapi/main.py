# FastAPI benchmark app, written as the FastAPI tutorial writes each piece: `async def` path operations where
# nothing blocks, `def` ones (run in the thread pool) for the database, each opening its session with
# `with Session(engine)` as the first FastAPI chapters of the SQLModel tutorial do.
#
# Not the later `Depends(get_session)` shape: there the session, and so its pooled connection, lives until the
# response is serialised and sent, and both of those steps wait for a thread-pool thread. With fewer connections
# (4) than threads (40) every thread ends up waiting for a connection that only a thread could give back: the app
# stops answering under 64 connections. Here the connection goes back to the pool in the thread that took it.
import os
from pathlib import Path

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import HTMLResponse, PlainTextResponse
from fastapi.templating import Jinja2Templates
from pydantic import BaseModel, ConfigDict
from sqlalchemy import create_engine, select
from sqlalchemy.orm import DeclarativeBase, Mapped, Session, mapped_column

BASE_DIR = Path(__file__).resolve().parent
DB_PATH = os.environ.get("BENCH_DB") or str(BASE_DIR.parent.parent / "db" / "bench.sqlite3")

# A file database gets SQLAlchemy's QueuePool by default; only its size is set here. `check_same_thread` is off
# because the thread pool hands a pooled connection to different threads (as the FastAPI SQL tutorial does).
engine = create_engine(
    f"sqlite:///{DB_PATH}",
    connect_args={"check_same_thread": False},
    pool_size=int(os.environ.get("BENCH_DB_POOL", "4")),
    max_overflow=0,
)


class Base(DeclarativeBase):
    pass


class Item(Base):
    __tablename__ = "items"

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str]
    value: Mapped[int]


class ItemOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    name: str
    value: int


class Message(BaseModel):
    message: str


class Resource(BaseModel):
    route: str
    id: str


TEMPLATE_ITEMS = [{"id": i, "name": f"Item {i} & <co>", "price": i * 7} for i in range(1, 21)]

app = FastAPI()
templates = Jinja2Templates(directory=BASE_DIR / "templates")


@app.get("/plaintext", response_class=PlainTextResponse)
async def plaintext():
    return "Hello, World!"


@app.get("/json", response_model=Message)
async def json():
    return {"message": "Hello, World!"}


@app.get("/template", response_class=HTMLResponse)
async def template(request: Request):
    return templates.TemplateResponse(request=request, name="items.html", context={"items": TEMPLATE_ITEMS})


def resource_route(name: str):
    async def read_resource(id: str):
        return {"route": name, "id": id}

    return read_resource


for n in range(100):
    app.add_api_route(
        f"/api/v1/resource{n}/{{id}}", resource_route(f"resource{n}"), methods=["GET"], response_model=Resource
    )


@app.get("/db/item/{item_id}", response_model=ItemOut)
def read_item(item_id: int):
    with Session(engine) as session:
        item = session.get(Item, item_id)
        if item is None:
            raise HTTPException(status_code=404, detail="Item not found")
        return item


@app.get("/db/items", response_model=list[ItemOut])
def read_items():
    with Session(engine) as session:
        return session.scalars(select(Item).order_by(Item.id).limit(20)).all()
