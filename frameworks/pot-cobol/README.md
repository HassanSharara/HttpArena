# pot-cobol

An HTCPCP ([RFC 2324](https://www.rfc-editor.org/rfc/rfc2324)) coffee pot in COBOL, for the
December Hackathon. One source file, `pot.cob`, built with GnuCOBOL 3.2 from Debian trixie's
packages.

## How it works

- **Networking.** COBOL from the socket up: the program `CALL`s the C library for each system
  call (`socket`, `setsockopt`, `bind`, `listen`, `accept4`, `epoll_create1`, `epoll_ctl`,
  `epoll_wait`, `recvfrom`, `sendto`, `close`, `fork`, `sched_getaffinity`). The three that
  run for every request go through `syscall()`, which skips glibc's cancellation wrappers.
  `cobc -fstatic-call` compiles each `CALL` to a plain C call. The C structures are COBOL
  records: `sockaddr_in` with the port as big-endian `COMP`, `epoll_event` as three
  `BINARY-LONG`s. There is no C source in the entry.
- **Concurrency.** One process per CPU in the container's affinity mask. The first forks the
  others and then serves as well. Each process opens its own listener on port 8080 with
  `SO_REUSEPORT`, so the kernel spreads new connections over them. Each runs its own
  level-triggered epoll loop over non-blocking sockets.
- **Accepting.** A connection starts with its listener's options, so `TCP_NODELAY` is set
  once, on the listener. One connection is accepted per event, and the next wait reports any
  other. A worker then serves about 25 connections at a time instead of all it could hold,
  and their sockets stay in cache: +3% on the bench host. The rest wait in the kernel's
  accept queue, so most answers take well under a millisecond and a connection's first one
  can take tens of milliseconds.
- **HTTP/1.1.** A request is read in one pass, left to right. The parser asks first for what a
  request usually holds, in the case it is usually written in (`BREW `, `Host:`,
  `Content-Type: message/coffeepot`, a one-digit `Content-Length`), and takes anything else
  the long way: header names in any case, OWS, an LF without its CR. An LF put after the
  last byte read stops every scan, so a scan tests one thing per byte. The body is
  `Content-Length` bytes. Every whole request in a read is answered in order, so pipelining
  works, and the answers go out in one `send`. A request that is not all there yet is kept
  for the next read. Answers the socket can't take yet are kept too, and the connection
  waits for `EPOLLOUT` before it is read again. Connections stay open unless the client asks
  for `Connection: close` or speaks HTTP/1.0 without keep-alive.
- **HTCPCP.** The pot comes from the target (`/pot-N`, or one of the RFC's 23 coffee
  schemes, byte for byte, found by length). `pot-0` is a teapot, whatever else the request
  asks for. An addition's name is found by its length. A weight is two binary numbers: the
  digits before the point, and the first nine after it, in billionths. An insertion sort puts
  the heaviest first and keeps equal weights in the order they came. Every answer is built
  for its own request: the head of its kind, then the `Content-Length` of its body, then
  the body.

## Notes on GnuCOBOL

- These compile to calls into libcob, and the code that runs for every request avoids them:
  - `COMPUTE`, `MULTIPLY`, `DIVIDE`, `ADD ... GIVING`, and arithmetic inside a condition
    (`IF P > RLEN + 1`). They run libcob's decimal arithmetic, on GMP.
  - A `MOVE` of a numeric literal other than `ZERO`, and a `MOVE` between binary items of
    different sizes.
  - Intrinsic functions, `INSPECT`, and a comparison of two fields of variable length.
  - A `CALL ... RETURNING` a binary item, which stores the result with `cob_set_int`. A
    `CALL` here returns into a `POINTER` instead: cobc then declares the function as
    returning `void *` and stores the result as it is. The low half, a `BINARY-LONG`
    redefining it, is the C function's `int`.
- These compile to plain C: `ADD` and `SUBTRACT` on binary items, a `MOVE` between items of
  one size, `MOVE ZERO`, `SET`, reference modification, and comparisons with literals.
- To check what a statement becomes, `cobc -C` writes the C. Measured with callgrind, a
  request takes about 2,200 instructions in the program and the C library around it.
- At start, libcob prints `Warning: program compiled against libxml 212 using older 209`.
  It's harmless: Debian's libxml2 is 2.9.14 under a 2.12.7 version number.

## Limits

- A request's head and body together fit in 16 KiB. A longer head gets 431, a longer body
  413, and both close the connection.
- No chunked bodies: a `Transfer-Encoding` gets 501.
- IPv4 only, on `0.0.0.0:8080`.
- `SIGTERM` doesn't stop the pot. libcob's handler prints `termination (signal)` and raises
  the signal again, which the kernel drops for PID 1. `docker stop` ends the pot with
  `SIGKILL` once the grace period is over.
