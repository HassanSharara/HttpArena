# pot-cobasm

An HTCPCP pot in COBOL, compiled with cobasm (COBOL to x86-64 assembly, then `as` and `ld`).
Source: https://github.com/cobolverse/http-arena-cobasm (`pot.cbl`) and https://github.com/cobolverse/cobasm.
The Dockerfile pulls the image built from that source, pinned by digest.

## Settings other than the defaults

- Workers: one process per CPU reported by `sched_getaffinity` (one worker if the query fails). Workers are not individually CPU-pinned. Each has a separate listener for kernel-side load distribution via `SO_REUSEPORT`.
- TCP: an IPv4 nonblocking listener on `0.0.0.0:8080`, with `SO_REUSEADDR`, `SO_REUSEPORT` and `TCP_NODELAY` (inherited by accepted sockets); requested listen backlog 65,535, subject to the kernel's cap. `TCP_DEFER_ACCEPT=1` defers listener readiness until data or a timeout; ordinary listener behavior is retained if the option is unavailable.
- I/O: level-triggered `EPOLLIN` for listening and connected sockets; `epoll_wait` returns up to 512 events per call and blocks until an event. Each listener event attempts at most 1 nonblocking accept before handling other events, limiting accept monopolization. After successful epoll registration, immediately attempt a nonblocking read on the new socket, using the same parser and per-request response builder. A socket reported as EPOLLERR/EPOLLHUP is closed without a read; a zero-byte receive also closes it. Sends use `MSG_NOSIGNAL` and retry positive partial sends; a nonpositive send closes the connection rather than waiting for writable events.
- Buffers and limits: per worker, 8,192 descriptor-indexed connection slots (descriptors numbered 8192 or higher are rejected), up to 1,024 bytes retained for an incomplete request across receives, a 16 KiB input workspace (16,383 data bytes plus sentinel), and a 64 KiB output workspace (flushed above 60,000 bytes and at the end of a batch). At most 64 additions are retained; q-values are represented in thousandths.
- Responses are assembled for each request, including the 406 menu; the Content-Length digits are generated from that response's length. The underlying menu names and URI schemes are protocol constants, not cached serialized response bodies.
- Build: image source pinned in the submission; the included cobasm compiler translates directly to x86-64 assembly (`python3 cobasm.py pot.cbl -o pot`), invoking `as --64` and `ld -static -nostdlib -z noexecstack`. The binary runs without a C library in a `scratch` image; `--epoll-spin` is not enabled.
