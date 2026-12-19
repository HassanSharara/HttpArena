# pot-cobol

An HTCPCP ([RFC 2324](https://www.rfc-editor.org/rfc/rfc2324)) coffee pot in COBOL, for the
December Hackathon. One source file, `pot.cob`, built with GnuCOBOL 3.2 from Debian trixie's
packages.

## How it works

- **Networking.** COBOL from the socket up: the program `CALL`s the C library for each system
  call (`socket`, `setsockopt`, `bind`, `listen`, `accept4`, `epoll_create1`, `epoll_ctl`,
  `epoll_wait`, `read`, `send`, `close`, `fork`, `sched_getaffinity`). `cobc -fstatic-call`
  compiles each `CALL` to a plain C call. The C structures are COBOL records:
  `sockaddr_in` with the port as big-endian `COMP`, `epoll_event` as three `BINARY-LONG`s.
  There is no C source in the entry.
- **Concurrency.** One process per CPU in the container's affinity mask. The first forks the
  others and then serves as well. Each process opens its own listener on port 8080 with
  `SO_REUSEPORT`, so the kernel spreads new connections over them. Each runs its own
  level-triggered epoll loop over non-blocking sockets.
- **HTTP/1.1.** Requests are parsed line by line from the bytes read: the request line, then
  the headers. Header names are matched in any case. The body is `Content-Length` bytes.
  Every whole request in a read is answered in order, so pipelining works, and the answers go
  out in one `send`. A request that is not all there yet is kept for the next read. Answers
  the socket can't take yet are kept too, and the connection waits for `EPOLLOUT` before it
  is read again. Connections stay open unless the client asks for `Connection: close` or
  speaks HTTP/1.0 without keep-alive.
- **HTCPCP.** The pot comes from the target (`/pot-N`, or one of the RFC's 23 coffee
  schemes, byte for byte). `pot-0` is a teapot. `Accept-Additions` is read only for a coffee
  pot. Weights are kept as 18 digits of text, 9 before the point and 9 after, and compared as
  text. An insertion sort puts the heaviest first and keeps equal weights in the order they
  came. Every answer is built for its own request.

## Notes on GnuCOBOL

- `COMPUTE`, `MULTIPLY`, `DIVIDE`, `ADD ... GIVING`, and a `MOVE` of a numeric literal
  compile to calls into libcob's decimal arithmetic, which runs on GMP.
- `ADD`, `SUBTRACT`, a `MOVE` between binary items, `MOVE ZERO`, `SET` on an index, and
  comparisons of characters or text compile to plain C.
- The code that runs for every request keeps to the second kind. To check what a statement
  becomes, `cobc -C` writes the C.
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
