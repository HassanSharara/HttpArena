# Caph

[Caph](https://caphserver.com) ([Nexaaly/Caph](https://github.com/Nexaaly/Caph)) is a reverse proxy, load balancer, and static file server for Linux written in Rust on three pinned runtime crates (`tokio`, `rustls`, and `aws-lc-rs`). Every protocol (HTTP/1.1, HTTP/2, HPACK, QUIC, HTTP/3, QPACK, ACME, DNS, caching, and compression) is implemented directly in the workspace.

## Architecture and fast paths

* Thread per core `SO_REUSEPORT` TCP workers with balanced admission time one hop TCP and TLS connection handoff (`(active, pending)` key with probe cursor spread) and two stage per worker TLS admission control, dedicated per worker active epoll slab reactors for plain HTTP/1.1 (`PlainH1Reactor` with quiet handoff to `idle.rs`) and transport independent HTTP/2 (`H2Reactor` with generation tagged slots, conditional `EPOLLOUT`, deduplicated FIFO `ready_queue`, Two Phase Ready Set Flush `RSF`, zero busy spin, `1000 us` drive wall budget across up to two sub rounds, in reactor TX backpressure pause and resume hysteresis at `128 KiB` / `64 KiB`, coalesced async static misses via a shared bounded filesystem pool woken by Linux `eventfd`, and seamless escalation to Tokio `Driver` for genuine slow paths), and per worker `SO_REUSEPORT` QUIC UDP reactors on one `current_thread` Tokio runtime per available CPU. When the worker count matches the process's inherited Linux CPU affinity mask (`sched_getaffinity`) and exceeds one, each worker thread pins itself 1 to 1 to a distinct allowed CPU while restoring the full inherited CPU mask on Tokio's `spawn_blocking` threads and shared `caph-fs-*` filesystem pool threads; this keeps per core `SO_REUSEPORT` socket queues, HTTP/2 TLS connection state, and worker local file cache `Arc<[u8]>` buffers local to each core's L1/L2 cache and eliminates cross CCD scheduler migration on multi chiplet servers while respecting container cpuset limits.
* Zero copy borrowed HTTP/1.1 head parsing and transactional synchronous turn execution (`run_sync_h1_turn`) with preformatted `200 OK` heads, bounded buffered chunked decoding, worker owned scratch buffers, and inline vectored fast module writes, alongside inline HTTP/2 (8 bit Huffman LUT decoding, prevalidated dynamic HPACK fast decode with precomputed wire upper bounds, single owner `SharedDataRun` zero copy response framing with `80 KiB` stream bursts, compact `4 KiB` `OutputQueue::inline` with pre growth compaction across pure inline and segmented modes, immediate clearing when `inline_segments` reaches zero, and bounded hysteresis shrinking above `16 KiB` back to `8 KiB`, bounded Terminal DATA Grouping `TDG` using worker reusable `2048 B` `TerminalRun` scratch, Two Phase Ready Set Flush `RSF` deferring pure inline responses below `16 KiB` into a reusable `FlushBatch` of up to 64 slots that drains early on the sixteenth entry and unconditionally in Phase B, worker local `8 KiB` `rx_input_scratch` returned on drain with `1` to `1024 B` detached exact sized tails and strict `32 KiB` compaction for larger partial frames, bounded `128 KiB` `HEADERS` intake backpressure, work conserving multi round `DATA` scheduling, inline first stream body queues, warm front cache inline static responses up to `256 B` (`H2_INLINE_BODY_MAX = 256`, matching `TERMINAL_BODY_MAX`) without body `Arc::clone` while larger cached static bodies emit zero copy `SharedDataRun` segments guarded by a per cache monotonic invalidation epoch, direct `rustls::Writer::write_vectored` userspace TX via `RawRustlsStream` with a worker local `68 KiB` `GatherSlab` and `AdaptiveCipherSinkCore` coalescing bursts up to `4 KiB` and sending bulk ciphertext directly via zero copy `sendmsg`, per slot `TxCreditState` ciphertext first draining staging `0` new plaintext while `wants_write()` is active and resuming with fair `64 KiB` plaintext TX quanta with `16 KiB` TLS record aligned backward trimming, `64 KiB` `TCP_NOTSENT_LOWAT`, worker owned `16x4` associative `WorkerRouteMemo` with an inline L0 single URI fast path (`0 B` heap per connection) and compact `2,120 B` `StaticPlanCache` with hoisted epoch metadata and idle trimming, and cooperative per drive budgeting) and HTTP/3 (static QPACK with inline storage) fast paths that serve both cached `serveFiles` assets and in process `Module` handlers directly on worker pooled scratch buffers without per request task spawns.
* Server side TLS 1.3 cipher preference (`TLS_AES_128_GCM_SHA256` ahead of 256 bit and ChaCha20 via `ignore_client_order`), default buffered userspace `rustls` HTTP/2 transport (`RawRustlsStream` with direct `rustls::Writer::write_vectored`, `68 KiB` send buffer limit, `GatherSlab`, and `AdaptiveCipherSinkCore`) inside `H2Reactor`, opt in Linux kernel TLS (`SOL_TLS` kTLS) offload gated on `CAPH_KTLS=1` and strictly ALPN gated to negotiated HTTP/2 (`h2`) with zero fill free RX reads and full RFC 8446 control plane handling (`close_notify`, alerts, `KeyUpdate`, and graceful rekey limit drain) shared between `KtlsStream` and nonblocking `RawKtlsStream`, and direct concrete buffered `ServerTls<TcpStream>` (`96 KiB` send buffer limit, thread local `16 KiB` scalar record coalescing, and skipped drained flushes) for HTTP/1.1 TLS plus automatic userspace fallback whenever the kernel lacks `tls.ko` or declines offload.
* The QUIC UDP reactor batches reads with `recvmmsg`, transmits paced bursts with `sendmmsg` and `UDP_SEGMENT` GSO, streams cached `Arc<[u8]>` bodies with zero copy via `Connection::write_shared`, and runs RFC 8899 DPLPMTUD with automatic fallback on `EMSGSIZE` or unsupported offload.

## In process Rust modules

`module/` is a zero external dependency wrapper crate (`caph-httparena`) that depends only on Caph's local `caph` and `caph-proxy` crates, registers three `caph_proxy::Module` implementations via `ModuleRegistry`, and hands off to `caph::main_with_modules`:

* `httparena`: answers `/pipeline` (`GET`/`HEAD` `"ok"`), `/baseline11`, `/baseline2` (`GET`/`HEAD`/`POST`, summing integer query parameters and optional `POST` body integers into the worker's recycled response buffer), and `/spec` (`GET`, `HEAD`, `OPTIONS`, `POST` byte exact echo) behind the exact same parsers, listeners, and inline fast paths, opting in to `accepts_empty_headers()` since none of these handlers inspect request headers.
* `httparena_headers`: answers `/spec/headers` (`GET`, `POST` header echo) with full `ModuleHeaders` inspection enabled.
* `httparena_json`: parses `/data/dataset.json` once at startup into typed Rust fields (never pre serialized JSON text) and serializes `{"items":[...],"count":N}` freshly per request for `GET`/`HEAD` `/json/{count}?m={multiplier}` with computed `total = price * quantity * m`.

Static assets under `/static/*` remain served by Caph's native `serveFiles` handler with ready packed `.zst`, `.br`, and `.gz` sidecars and a bounded per worker file cache backed by nonblocking stale while revalidate (strictly bounded by `MAX_STALE_AGE`), coalesced async cold and stale misses inside `H2Reactor` running on a shared process wide bounded filesystem pool (`clamp(ceil(cpus / 8), 1, 8)` threads restoring the inherited pre pinning CPU affinity mask, queue capacity `4096`, up to `4096` coalesced waiters applied in `128` waiter slices per drive), and a 16 shard cross worker `StatOracle` metadata deduplicator that revalidates `(dev, ino, len, mtime, ctime)` after one second while keeping file bodies strictly worker local.

## Configuration

* `accessLog off`: disables per request JSON access logs during benchmarks.
* `httpPort 8080` and `httpsPort 8443`: binds only the arena ports (`:8080` plaintext HTTP/1.1, `:8081` HTTP/1.1 over TLS, `:8443` HTTP/2 over TCP and HTTP/3 over QUIC, and `:9000` live reloading TLS when `/certs-tls` is mounted) without opening port 80.
* `maxConnectionsPerClient off`: disables the default 512 per IP connection cap so all load generator connections from `localhost` are admitted while `maxConnections auto` still guards open file descriptors.
* `http2 { altSvc off; contentLength minimal; }`: opts into RFC 9113 stream framed HTTP/2 responses without repeating `Alt-Svc` headers on port 8443 while keeping `Content-Length` on `HEAD`, `205`, `206`, and empty bodies and keeping `Date` and `Content-Type` on every response.
* `tls ... fallback`: serves the mounted certificate for both SNI and no SNI TLS handshakes, and `start.sh` switches to `Caphfile.tls` automatically whenever `/certs-tls/server.crt` and `/certs-tls/server.key` are mounted for the opt in `tls_check` rotation probes on `:9000`.

## Build

* Pinned upstream commit (`CAPH_REF`) built on `rust:1.98-trixie` with locked upstream dependency fetching (`cargo fetch --locked` from `/src/Cargo.toml`, copying `/src/Cargo.lock` into `/module` before running `cargo test --offline` and both `cargo build --release --locked --offline` PGO passes with zero external crate downloads), packaged into `debian:trixie-slim` containing only the stripped `caph` binary, `Caphfile`, `Caphfile.tls`, and `start.sh`.
* Compiled with `RUSTFLAGS="-C target-cpu=native"` and `CFLAGS="-O3 -march=native"` for the benchmark host CPU, so the image must be built on a CPU compatible with the execution host.
* Two stage Rust PGO (`-C profile-generate` and `-C profile-use` with explicit `--target`, matching fat LTO, and `llvm-tools` `llvm-profdata`): `pgo-train.sh` pins the instrumented training server to at most two CPUs via `taskset` during the build stage and exercises all eight scored profiles against temporary self signed certificates, synthetic static assets under `/tmp`, and a temporary synthetic dataset removed on exit. No training assets, certificates, or build tools are copied into the runtime image.

## Profiles and verification tracks

* `baseline` and `limited-conn` (port 8080, HTTP/1.1)
* `json-tls` and `static-tls` (port 8081, HTTP/1.1 over TLS 1.3)
* `baseline-h2` and `static-h2` (port 8443, HTTP/2 over TLS 1.3)
* `baseline-h3` and `static-h3` (port 8443/udp, HTTP/3 over QUIC)
* `spec`: `h1`, `h2`, and `h3` protocol compliance suites
* `resilience`: adversarial slow, parser, TLS, and descriptor exhaustion attacks
* `tls_check`: live certificate rotation, SNI, session resumption, `close_notify`, and vulnerability scan on port 9000

## Running locally

```bash
./scripts/validate.sh caph
./scripts/spec.sh caph
./scripts/benchmark.sh caph baseline,limited-conn,json-tls,static-tls,baseline-h2,static-h2,baseline-h3,static-h3
./scripts/resilience.sh caph
```
