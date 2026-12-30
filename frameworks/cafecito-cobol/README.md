# cafecito-cobol

A hand-written pure COBOL HTTP/1.1 and HTCPCP (RFC 2324) server for the [HTTP Arena December Hackathon](https://http-arena.com/hackathon/), compiled with GnuCOBOL 3.2.

## Layout

- `host/server.cob` is the server: sockets, worker setup, epoll/poll event loop, single-pass HTTP/1.1 framing, keep-alive, pipelining, RFC 2324 HTCPCP request handling, and runtime response construction.
- `host/sys.c` is a small `O_NONBLOCK` helper used only on macOS (not Linux and not copied into or compiled by the `Dockerfile`), because macOS `fcntl` is variadic and COBOL `CALL` does not pass variadic arguments. On Linux, `socket(SOCK_STREAM | SOCK_NONBLOCK)` and `accept4(..., SOCK_NONBLOCK)` are called directly from COBOL with no C source compiled.
- `scripts/build.sh` builds the binary locally; `scripts/pgo_train.py` drives varied RFC 2324 traffic during the two-stage compiler PGO build.
- `tests/check_http.py` runs HTTP/1.1 and HTCPCP compliance checks against a running server.
- `bench/` holds small local throughput probes.
- `Dockerfile` and `meta.json` are the HttpArena entry (`language` COBOL, test `htcpcp`).

## RFC 2324 Compliance

- **Single general request path:** `EVENT-LOOP` in `host/server.cob` frames and handles every request through the same unified single-pass HTTP/1.1 and RFC 2324 parser regardless of `Host` header value or length, header order, extra headers, header-name casing, URI authority, or pot number length.
- **Runtime-computed responses:** Every HTTP response (200, 400, 406, and 418) is assembled at runtime directly into the send buffer from constant header prefixes, runtime decimal `Content-Length` formatting, and the computed body. No whole responses or pre-joined 406 menu bodies are stored at build or startup, and no responses are cached or shared across requests.
- **RFC 2324 rules:**
  - `pot-0` (including `/pot-0`, `/pot-00`, and any of the 23 coffee URI schemes targeting `/pot-0`) answers `418 I'm a teapot` with body `short and stout` before method, content type, or additions are checked.
  - `BREW` and `POST` are accepted equivalently; both `message/coffeepot` and `application/coffee-pot-command` are accepted.
  - `Accept-Additions` parses comma-separated additions with optional OWS and `;q=` weights on the fly across any number of `Accept-Additions` header lines within the 4096-octet request limit; unknown additions (including `Sugar`) answer `406 Not Acceptable` with the 14-item RFC menu joined at runtime by `, `.
  - `200 OK` carries `Safe: no` when any poured alcohol addition (`Whisky`, `Rum`, `Kahlua`, `Aquavit`) has `q > 0`, otherwise `Safe: if-user-awake`. Body is `stopped` for `stop`, `black` when no additions pour, or poured additions sorted stably descending by `q` and joined by `, `.

## Runtime and Build Declarations

Per the HttpArena Implementation Rules (*Declare what the entry is*), the following non-default runtime, OS, and compiler settings are declared:

- **Worker count and CPU pinning (Linux):** On Linux, `CHOOSE-WORKERS` reads the process CPU affinity mask via `sched_getaffinity` and forks one worker process per allowed CPU (respecting the container cpuset; an optional `WORKERS` environment variable overrides the count for local testing). `LOAD-CPU-LIST` and `PIN-WORKER` then pin each worker `i` to allowed CPU `i mod N` via `sched_setaffinity` so workers stay on distinct cores without migrating across CPUs.
- **Per-worker `SO_REUSEPORT` listeners and socket options:** Each worker binds its own `0.0.0.0:8080` listening socket with `SO_REUSEADDR`, `SO_REUSEPORT`, `TCP_NODELAY`, and (on Linux) `TCP_DEFER_ACCEPT` (1 second), with listen backlog `65535`. On Linux, `EVENT-LOOP` performs an immediate non-blocking `recvfrom` on each newly accepted socket before registering it with `epoll`, closes sockets reporting `EPOLLERR` or `EPOLLHUP` directly, and sends all responses with `MSG_NOSIGNAL`.
- **Direct Linux `syscall()` invocations:** Hot-path I/O calls (`epoll_wait` / `epoll_pwait`, `accept4`, `recvfrom`, `sendto`, `close`) invoke libc `syscall()` directly from COBOL (`-fstatic-call`) to avoid glibc pthread cancellation wrapper overhead.
- **Compiler flags and PGO+LTO:** The `Dockerfile` and Linux branch of `scripts/build.sh` compile pure COBOL (`host/server.cob`) with GnuCOBOL 3.2 (`gnucobol3=3.2-3` on pinned `debian:trixie-20261123-slim`) using `-O3 -fstatic-call -D LINUX` plus `-march=x86-64-v2 -fno-plt` on x86-64 (`-D ARM64` on aarch64), `-flto`, and two-stage GCC PGO (`-fprofile-generate` / `-fprofile-use -fprofile-correction`). PGO training runs `scripts/pgo_train.py`, which sends varied RFC 2324 HTCPCP traffic covering diverse `Host` headers, shuffled header orders, extra headers, lowercase/title-case headers, all 23 coffee schemes with varied authorities, single- and multi-digit pot numbers, varied addition counts and weight formats, pipelined requests, HTTP/1.0, and error cases.

## Build

Local, for the machine you are on (macOS constants are the default on non-Linux):

```sh
scripts/build.sh
WORKERS=1 ./build/server
```

Image for linux/amd64:

```sh
docker build --platform linux/amd64 -t cafecito-cobol .
docker run --rm -p 8080:8080 cafecito-cobol
```

## Test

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
