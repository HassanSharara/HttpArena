import asyncio
from collections.abc import Iterable
from pathlib import Path

import msgspec
from rapis import (
    App,
    GZipMiddleware,
    HTTPError,
    MsgSpecParser,
    Request,
    Response,
    Router,
)

router = Router()
router.parser = MsgSpecParser()
items_router = Router(prefix="/json")
items_router.middlewares.append(GZipMiddleware(minimum_size=0))
router.include_router(items_router)

decode_document = msgspec.json.Decoder(dict | list).decode
dataset = msgspec.json.decode(Path("/data/dataset.json").read_bytes(), type=list[dict])


def plain(value: int) -> Response:
    return Response(200, [("content-type", "text/plain")], str(value).encode())


@router.get("/baseline11")
async def baseline(a: int, b: int) -> Response:
    return plain(a + b)


@router.post("/baseline11")
async def baseline_post(request: Request, a: int, b: int) -> Response:
    try:
        value = int(await request.proto())
    except ValueError as exc:
        raise HTTPError(400, "Expected an integer") from exc
    return plain(a + b + value)


@router.get("/delay/{ms}")
async def delay(ms: int) -> Response:
    if ms < 0:
        raise HTTPError(400, "Expected a non-negative delay")
    await asyncio.sleep(ms / 1000)
    return plain(ms)


@items_router.get("/{count}")
async def items(count: int, m: int) -> dict:
    if not 1 <= count <= len(dataset):
        raise HTTPError(400, "Invalid item count")
    return {
        "items": [
            {**item, "total": item["price"] * item["quantity"] * m}
            for item in dataset[:count]
        ],
        "count": count,
    }


@router.post("/echo")
async def echo(request: Request) -> Response:
    body = await request.proto()
    return Response(200, [("content-type", "application/octet-stream")], body)


def reorder(document: dict | list, k: int) -> None:
    children: Iterable[object]
    if isinstance(document, list):
        document.reverse()
        if document and (shift := k % len(document)):
            document[:] = document[-shift:] + document[:-shift]
        children = document
    else:
        children = document.values()
    for child in children:
        if isinstance(child, (dict, list)):
            reorder(child, k)


@router.post("/json")
async def json_round_trip(request: Request, k: int) -> dict | list:
    if not 0 <= k <= 999_999_999:
        raise HTTPError(400, "Invalid rotation")
    try:
        document = decode_document(await request.proto())
        reorder(document, k)
    except RecursionError as exc:
        raise HTTPError(400, "JSON nesting too deep") from exc
    return document


app = App(router)
