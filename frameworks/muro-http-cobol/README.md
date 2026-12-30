# muro-http-cobol

A Muro-emitted COBOL HTCPCP (RFC 2324) server for the [HTTP Arena December Hackathon](https://http-arena.com/hackathon/), compiled with GnuCOBOL 3.2.

Every request's HTCPCP handling runs in COBOL emitted directly by `muro emit --backend cobol` from the checked Muro book `muro/htcpcp.muro`. Hand-written COBOL is limited to sockets, worker setup, the epoll/poll event loop, and generic HTTP/1.1 framing and byte transport.

## Layout

- `muro/htcpcp.muro` is the checked Muro book specifying all RFC 2324 HTCPCP rules: request-target and coffee-scheme validation, pot number (`pot-0` teapot check), method acceptance (`BREW`/`POST`), `Content-Type` validation, `Accept-Additions` parsing (items, OWS, `;q=` weights, multiple header lines), menu validation, stable descending sorting, `Safe`, status selection, decimal `Content-Length` formatting, and HTTP response construction.
- `core/htcpcp.cob` is the verbatim, unmodified COBOL emitted by `muro emit --backend cobol` from `muro/htcpcp.muro` using [murolang/muro](https://github.com/murolang/muro) `v0.29.43` (commit `6303bb867ef97f58c5316df3fbdaf84de93d7be2`). It exports two subprograms:
  - `PROGRAM-ID. REPLY-AT`: takes five generic HTTP/1.1 slices (method, request-target, raw `Content-Type` header value, raw `Accept-Additions` header value, and body) framed by the host and returns the full HTTP response (`Bytes`).
  - `PROGRAM-ID. REPLY`: takes a raw length-prefixed HTTP request (`Slice`) and returns the full HTTP response (`Bytes`). Used for requests with multiple `Accept-Additions` headers, malformed request lines or framing errors, and the oracle check in `tests/`.
- `host/server.cob` is the hand-written COBOL I/O and generic HTTP/1.1 framing host: sockets, worker spawning and CPU pinning, epoll/poll event loop, keep-alive, pipelining, `Content-Length` and `Connection` framing, slicing the raw request components, calling `REPLY-AT` or `REPLY` in `core/htcpcp.cob`, and sending the response bytes returned by the core. It performs no HTCPCP parsing, validation, sorting, menu, `Safe`, or response construction.
- `host/sys.c` is a small `O_NONBLOCK` helper used only on macOS (not Linux and not copied into or compiled by the `Dockerfile`), because macOS `fcntl` is variadic and COBOL `CALL` does not pass variadic arguments. On Linux, `socket(SOCK_STREAM | SOCK_NONBLOCK)` and `accept4(..., SOCK_NONBLOCK)` are called directly from COBOL with no C source compiled.
- `scripts/emit.sh` regenerates `core/htcpcp.cob` from `muro/htcpcp.muro`; `scripts/check_emitted.sh` re-emits into a temporary directory and fails if `core/htcpcp.cob` differs by even one byte; `scripts/build.sh` builds the binary locally; `scripts/pgo_train.py` drives varied RFC 2324 traffic during the two-stage compiler PGO build.
- `tests/` checks the emitted `REPLY` program against the hackathon oracle and tests general HTTP/1.1 compliance against the running server.
- `bench/` holds small local throughput probes.
- `Dockerfile` and `meta.json` are the HttpArena entry (`language` COBOL, test `htcpcp`).

## RFC 2324 Compliance

- **All HTCPCP logic in Muro-emitted COBOL:** Every request is framed generically by `host/server.cob` (regardless of `Host` header value or length, header order, extra headers, header-name casing, URI authority, or pot number length) and answered by `REPLY-AT` or `REPLY` in `core/htcpcp.cob`.
- **Runtime-computed responses:** Every HTTP response (200, 400, 406, and 418) is assembled at runtime in Muro-emitted COBOL from constant header prefixes, runtime decimal `Content-Length` formatting, and the computed body (including joining the 14-item 406 menu at runtime). No whole responses or pre-joined 406 menu bodies are prepared at build or startup, and no responses or parses are cached or shared across requests.
- **RFC 2324 rules (all in `muro/htcpcp.muro`):**
  - `pot-0` (including `/pot-0`, `/pot-00`, and any of the 23 coffee URI schemes targeting `/pot-0`) answers `418 I'm a teapot` with body `short and stout` before method, content type, or additions are checked.
  - `BREW` and `POST` are accepted equivalently; both `message/coffeepot` and `application/coffee-pot-command` are accepted.
  - `Accept-Additions` parses comma-separated additions with optional OWS and `;q=` weights across single or multiple header lines; unknown additions (including `Sugar`) answer `406 Not Acceptable` with the 14-item RFC menu joined at runtime by `, `.
  - `200 OK` carries `Safe: no` when any alcohol addition (`Whisky`, `Rum`, `Kahlua`, `Aquavit`) has `q > 0`, otherwise `Safe: if-user-awake`. Body is `stopped` for `stop`, `black` when no additions pour, or poured additions sorted stably descending by `q` and joined by `, `.

## Runtime and Build Declarations

Per the HttpArena Implementation Rules (*Declare what the entry is*, https://http-arena.com/docs/add-framework/implementation-rules/all-entries/), the following non-default runtime, OS, and compiler settings are declared:

- **Worker count and CPU pinning (Linux):** On Linux, `CHOOSE-WORKERS` reads the process CPU affinity mask via `sched_getaffinity` and forks one worker process per allowed CPU (respecting the container cpuset; an optional `WORKERS` environment variable overrides the count for local testing). `LOAD-CPU-LIST` and `PIN-WORKER` then pin each worker `i` to allowed CPU `i mod N` via `sched_setaffinity` so workers stay on distinct cores without migrating across CPUs.
- **Per-worker `SO_REUSEPORT` listeners and socket options:** Each worker binds its own `0.0.0.0:8080` listening socket with `SO_REUSEADDR`, `SO_REUSEPORT`, `TCP_NODELAY`, and (on Linux) `TCP_DEFER_ACCEPT` (1 second), with listen backlog `65535`. On Linux, `EVENT-LOOP` performs an immediate non-blocking `recvfrom` on each newly accepted socket before registering it with `epoll`, closes sockets reporting `EPOLLERR` or `EPOLLHUP` directly, and sends all responses with `MSG_NOSIGNAL`.
- **Direct Linux `syscall()` invocations:** Hot-path I/O calls (`epoll_wait` / `epoll_pwait`, `accept4`, `recvfrom`, `sendto`, `close`) invoke libc `syscall()` directly from COBOL (`-fstatic-call`) to avoid glibc pthread cancellation wrapper overhead.
- **Compiler flags and PGO+LTO:** The `Dockerfile` and Linux branch of `scripts/build.sh` compile pure COBOL (`host/server.cob` and `core/htcpcp.cob`) with GnuCOBOL 3.2 (`gnucobol3=3.2-3` on pinned `debian:trixie-20261123-slim`) using `-O3 -fstatic-call -D LINUX` plus `-march=x86-64-v2 -mtune=znver2 -fno-plt` on x86-64 (`-D ARM64` on aarch64), `-flto`, and two-stage GCC PGO (`-fprofile-generate` / `-fprofile-use -fprofile-correction`). PGO training runs `scripts/pgo_train.py`, which sends varied RFC 2324 HTCPCP traffic covering diverse `Host` headers, shuffled header orders, extra headers, lowercase/title-case headers, all 23 coffee schemes with varied authorities, single- and multi-digit pot numbers, varied addition counts and weight formats, pipelined requests, HTTP/1.0, and error cases.

## Build

Local, for the machine you are on (macOS constants are the default on non-Linux):

```sh
scripts/build.sh
WORKERS=1 ./build/server
```

Regenerate and verify `core/htcpcp.cob` from a `murolang/muro` checkout (`MURO_ROOT` defaults to `../muro`):

```sh
scripts/emit.sh
scripts/check_emitted.sh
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
python3 tests/check_http.py --port 8080
```

## Bench

With the server already listening:

```sh
python3 bench/brew.py --conns 4 --reqs 100
```

## Limits

A request larger than 4096 octets, or with a non-decimal or conflicting `Content-Length`, is refused with `400 Bad Request`. Up to 16 poured additions (with `q > 0`) are kept; a 17th poured addition is ignored. `Content-Type` must match `message/coffeepot` or `application/coffee-pot-command` exactly (after OWS trimming), with no parameters. An empty `q=` is treated as 0 and left out.
