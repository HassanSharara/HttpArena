# PACE

This entry uses the public C++20 APIs of [PACE 1.5.0 development snapshot (5e08891e)](https://github.com/TabNahida/PACE/commit/5e08891e24e33a65b68671db4ad087add9429e3d). PACE implements HTTP, the TLS handshake and record layer, and QUIC. OpenSSL supplies cryptographic primitives. The Dockerfile verifies the PACE and yyjson archives and builds the server without modifying the library.

## Build and runtime settings

- The build uses the balanced resource profile to limit per-connection memory at high concurrency. Native code generation and link-time optimization let the compiler optimize calls between the entry and the static libraries.
- One worker runs on each CPU in the process affinity mask. The worker startup callback pins each thread to its assigned CPU to keep its I/O context and dataset local. Linux prefers io_uring and can fall back to epoll.
- TCP listeners use an 8192-entry backlog to absorb connection bursts. The plaintext listeners enable the library's idle HTTP/1 connection redistribution so long-lived connections can move away from a busy worker.
- Long runs reuse connections for up to ten million requests. The HTTP/3 listener enables initial QUIC connection balancing across workers when supported by the kernel. The HTTP/3 concurrent stream and handler limits follow the transport's initial bidirectional stream allowance. Clients select the dedicated QUIC port directly, so the server omits Alt-Svc.
- WebSocket echo uses batches of up to 16 complete messages. It replies as soon as a batch is available and preserves message boundaries.

## Request handling

The server loads the mounted dataset as values on each worker. For every items request it recomputes the totals and selection, serializes them with yyjson and uses ISA-L level 2 when the client negotiates gzip. POST requests transform the supplied JSON. Unary gRPC uses generated Protobuf Lite messages and HTTP/2 trailers.

Static requests use PACE's `gateway::static_files` with revalidation and shared immutable bodies. The library fills the cache on demand, up to 256 entries and 32 MiB, to avoid repeatedly allocating and copying the same files. The handler selects precompressed siblings by content negotiation and reads ranges from the original file. No file contents are preloaded by the entry.
