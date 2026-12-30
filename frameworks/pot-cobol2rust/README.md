# pot-cobol2rust

An HTCPCP coffee pot ([RFC 2324](https://www.rfc-editor.org/rfc/rfc2324)) for the December
Hackathon, written in COBOL ([`pot.cbl`](pot.cbl)) and compiled with
[cobol2rust](https://github.com/cobolverse/cobol2rust).

- The `Dockerfile` clones cobol2rust at a pinned commit, compiles `pot.cbl` and runs the
  one binary on port 8080. Nothing is hidden: the source is in this folder.
- One process per CPU in the affinity mask, each with its own `SO_REUSEPORT` listener and
  epoll loop; every system call is a static `CALL` into the C library. Every answer is
  computed for its request.
- The entry's own checks (the hackathon validator, plus 2,010 requests and 110 odd
  connections diffed byte for byte against GnuCOBOL 3.2) live in
  [cobolverse/http-arena-cobol2rust](https://github.com/cobolverse/http-arena-cobol2rust).

## Settings other than the defaults

- Workers: one process per CPU reported by `sched_getaffinity` (one worker if the query fails). Workers are not individually CPU-pinned. Each has a separate listener for kernel-side load distribution via `SO_REUSEPORT`.
- TCP: an IPv4 nonblocking listener on `0.0.0.0:8080`, with `SO_REUSEADDR`, `SO_REUSEPORT` and `TCP_NODELAY` (inherited by accepted sockets); requested listen backlog 65,535, subject to the kernel's cap.
- I/O: level-triggered `EPOLLIN` for listening and connected sockets; `epoll_wait` returns up to 512 events per call and blocks until an event. Each listener event attempts at most 4 nonblocking accepts before handling other events, limiting accept monopolization. A zero-byte receive closes the connection; a failed receive closes it on EPOLLERR/EPOLLHUP. Sends use `MSG_NOSIGNAL` and retry positive partial sends; a nonpositive send closes the connection rather than waiting for writable events.
- Buffers and limits: per worker, 8,192 descriptor-indexed connection slots (descriptors numbered 8192 or higher are rejected), up to 1,024 bytes retained for an incomplete request across receives, a 16 KiB input workspace (16,383 data bytes plus sentinel), and a 64 KiB output workspace (flushed above 60,000 bytes and at the end of a batch). At most 64 additions are retained; q-values are represented in thousandths.
- Responses are assembled for each request, including the 406 menu; the Content-Length digits are generated from that response's length. The underlying menu names and URI schemes are protocol constants, not cached serialized response bodies.
- Build: cobol2rust's `machine` backend with `--static-call` translates to Rust, using the separately pinned cobfront frontend. The generated binary is compiled with `rustc -C opt-level=3 -C target-cpu=x86-64-v3 -C codegen-units=1 -C panic=abort`; the frontend is built with `cargo build --release`.
