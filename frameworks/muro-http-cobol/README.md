# muro-http-cobol

An HTTP and HTCPCP server in COBOL for the [HTTP Arena December Hackathon](https://http-arena.com/hackathon/). The RFC 2324 decisions are a Muro book, emitted to COBOL by `muro emit --backend cobol` ([murolang/muro#595](https://github.com/murolang/muro/pull/595)). The host only frames HTTP and moves bytes.

## Layout

- `muro/htcpcp.muro` is the checked book. `reply` takes one raw request and returns the full HTTP response.
- `core/htcpcp.cob` is that book, emitted. `scripts/emit.sh` regenerates it. Do not edit it by hand.
- `host/server.cob` is the server: sockets, the accept loop, Content-Length framing, keep-alive, and pipelining. `host/sys.c` sets `O_NONBLOCK`, because `fcntl` is variadic and a COBOL `CALL` does not pass the third argument.
- `tests/` checks the emitted `REPLY` program against the hackathon oracle.
- `bench/` holds a small local throughput probe.
- `Dockerfile` and `meta.json` are the HttpArena entry (`language` COBOL, test `htcpcp`).

## Where the RFC 2324 rules live

All of them are in `muro/htcpcp.muro`, and the same definitions are in the emitted `core/htcpcp.cob`.

- `pot-of`, `pot-from-uri`, `pot-from-path`, `scheme-ok`: `/pot-N`, or an absolute coffee URI whose scheme is one of the 23 names compared byte for byte. `pot-0` is a teapot and is decided before method, content type, and additions.
- `method-ok`: `BREW` and `POST`.
- `type-matches`: `message/coffeepot` or `application/coffee-pot-command`.
- `parse-adds`, `consider`, `q-take`, `menu-index`: `Accept-Additions`, optional `;q=` weights, and the menu. An unknown name, including Sugar, is not acceptable.
- `sort-all`, `join-adds`, `brew-text`: additions with q above 0, highest q first, equal weights left in request order. No such addition yields `black`. `stop` yields `stopped`.
- `safe-of`: `no` when Whisky, Rum, Kahlua, or Aquavit was poured with q above 0, otherwise `if-user-awake`. Only a 200 carries `Safe`.
- `reply`, `with-length`: status line, `Content-Type: text/plain`, `Content-Length`, and the body.

The host's only HTTP decision is a 400 `bad request` when the request is larger than 4096 octets or the `Content-Length` header is not a plain decimal. That limit is the slice capacity of the COBOL backend.

## Build

Local, for the machine you are on (macOS constants are the default):

```sh
scripts/build.sh
WORKERS=1 ./build/server
```

`WORKERS` defaults to the CPU count, capped at 32. Each process binds `0.0.0.0:8080` with `SO_REUSEADDR` and `SO_REUSEPORT`.

Regenerate `core/htcpcp.cob` from a Muro checkout that has the COBOL backend (`MURO_ROOT` defaults to `../muro-cobol`):

```sh
scripts/emit.sh
```

Image for linux/amd64:

```sh
docker build --platform linux/amd64 -t muro-http-cobol .
docker run --rm -p 8080:8080 muro-http-cobol
```

## Test

The oracle driver links `REPLY` and compares it to `scripts/hackathon/htcpcp.py` from an HttpArena checkout. Point `HTCPCP_ORACLE` at that file if it is not in the usual place:

```sh
cobc -x -free -o build/reply-drv tests/reply_drv.cob core/htcpcp.cob
HTCPCP_ORACLE=/path/to/htcpcp.py python3 tests/check_reply.py
```

With the server listening on port 8080:

```sh
python3 /path/to/htcpcp.py validate --port 8080
```

## Bench

With the server already listening:

```sh
python3 bench/brew.py --conns 4 --reqs 100
```

## Limits

A request bigger than 4096 octets is refused by the host. The book keeps 16 poured additions, so a 17th menu item with q above 0 is dropped. `Content-Type` must match exactly, with no parameters. An empty `q=` is treated as 0 and that addition is left out. Weights outside the validator's shapes (`1`, `0`, `0.d`, `0.dd`) are not guaranteed.
