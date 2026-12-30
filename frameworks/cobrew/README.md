# cobrew

An HTCPCP ([RFC 2324](https://www.rfc-editor.org/rfc/rfc2324)) coffee pot in COBOL for the
HttpArena December Hackathon. One source file, `cobrew.cob`, built with GnuCOBOL 3.2 from
Ubuntu 26.04's packages.

## How it works

- **Processes.** One worker process per CPU in the container's affinity mask
  (`sched_getaffinity`). The first process forks the others, and each pins itself to its
  own CPU with `sched_setaffinity`.
- **Networking.** Each worker opens its own listener on port 8080 with `SO_REUSEPORT`, so the
  kernel spreads connections over the workers. Each level-triggered listener accepts up
  to four connections per event. This bounds the work spent
  accepting connections before returning to clients. Client sockets use edge-triggered epoll
  to avoid repeatedly polling a ready socket. A full stream read rearms the descriptor, as
  does finishing a delayed write, so data already in the socket is processed.
  Accepted sockets inherit TCP_NODELAY from the listener. EPOLLRDHUP triggers a recheck
  after a short final read so clients can finish sending and read until EOF. SIGTERM
  reaches the epoll loop through signalfd so the process can exit normally.
  Every system call is a `CALL` into the C library, compiled by `cobc -fstatic-call` to a plain
  C call. The three that run for every request (`recvfrom`, `sendto`, `epoll_wait`) go through
  `syscall()`.
- **HTTP/1.1.** Each read is scanned for whole requests, left to right, with an LF sentinel
  after the last byte. The glibc byte-search routine `rawmemchr` finds each LF. The
  unsigned difference of the low 32 bits of two addresses in the same 4 KiB buffer gives
  the byte offset on little-endian linux/amd64. Header names are matched by length and exact case first, then
  case-insensitively. The body is `Content-Length` bytes. Every whole request in a read is
  answered in order (pipelining works) and the answers go out in one send. A request that is
  not all there yet is kept for the next read; an answer the socket can't take yet is kept and
  sent on `EPOLLOUT`. Connections stay open unless the client sends `Connection: close` or
  speaks HTTP/1.0 without keep-alive.
- **HTCPCP.** The pot comes from the target: `/pot-N`, or one of the RFC's 23 coffee schemes,
  byte for byte. `pot-0` answers 418 before anything else is looked at. Additions are found by
  length, weights are kept as billionths, and an insertion sort puts the heaviest first while
  keeping equal weights in request order. The parser consumes each addition and its
  parameters in one pass. Repeated Accept-Additions fields contribute in arrival order.
  A 406 joins the fourteen names in menu order at request time.
  A 418 uses the same length and body writer as a 200, and every answer's `Content-Length`
  is written digit by digit for that answer. Nothing is prepared at start or kept between
  requests but constant header bytes.

## Notes on GnuCOBOL

The per-request code avoids what compiles to calls into libcob: `MOVE` of a numeric or
alphanumeric literal (the program moves from constant items instead), `ADD`/`SUBTRACT ...
GIVING` (a `MOVE` and an `ADD` instead), `MULTIPLY`, and `CALL ... RETURNING` a binary item
(the calls return into a `POINTER`, whose low half is read through a `REDEFINES`). `cobc -C`
shows the C; what is left in the request path is plain C.

## Departures from the defaults

- **CPU pinning:** each worker pins itself to one CPU of the container's cpuset, so the
  workers never migrate and each keeps its sockets' state in its own cache.
- **Compiler flags:** `-O3` and `-march=x86-64-v3` let GCC inline and vectorize the C emitted
  by GnuCOBOL for contemporary amd64 CPUs. The image requires that instruction set.
- **Socket and loop settings:** `SO_REUSEADDR` and `SO_REUSEPORT` on each worker's listener,
  `TCP_NODELAY` on the listener (inherited by accepted sockets), a `listen` backlog of 65,535,
  up to 4 connections accepted per listener event, up to 256 events per `epoll_wait`,
  edge-triggered epoll on client sockets, and `MSG_NOSIGNAL` on every send.
- **Buffers:** the hot descriptor table is separate from partial requests to reduce cache
  misses. A short write allocates only the unsent byte count and retains the close flag.

## Profile-guided build

The build runs `inline.py` to expand selected COBOL paragraphs at their call sites.
Each expansion is a single-iteration inline PERFORM so an early paragraph exit
still returns to the caller. The result is COBOL. The script stays in the build stage.

GnuCOBOL emits C with static calls. GCC compiles that output twice. The first executable
records branch counts, which guide inlining and code layout in the second build. GNU C17
supports the external call declarations emitted by GnuCOBOL 3.2. Both passes use the
same unmodified compiler output.

The build-only Python client sends synthetic loopback requests to one worker. It varies
the methods, targets, header order and case, additions, weights and pipeline sizes.
Only the final COBOL executable and its runtime dependencies enter the runtime image.
Every request is parsed and answered afresh.

## Limits

- Requests up to 4 KiB including headers can span reads. More than 64 additions yield 431.
  A body over 1 KiB gets 413. No chunked bodies: a `Transfer-Encoding` gets 501.
- IPv4 only, on `0.0.0.0:8080`. File descriptors above 8191 are closed on accept.
