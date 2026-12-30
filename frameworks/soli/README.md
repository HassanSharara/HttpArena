# soli

[Soli](https://github.com/solisoft/soli_lang) is a Ruby-like language with an MVC web framework: a bytecode VM and an HTTP server in Rust, on hyper and rustls. The entry is a plain Soli app, run by the released Linux binary, pinned by version and SHA-256.

- `config/routes.sl` declares the routes. `/json/:count` and `/delay/:ms` are path parameters.
- `app/controllers/benchmark_controller.sl` holds the HTTP actions. The dataset is read from its mount and parsed once at start; every response is built and serialized for its request.
- `POST /json` parses the body with `JSON.parse`, reorders the arrays and answers with `render_json`. Malformed JSON gets a 400.
- `POST /echo` sends back `raw_body()`, the request body as `Bytes`.
- `/async-db` and `/fortunes` run raw SQL with bound parameters through `Model.find_by_sql`, Soli's documented call for raw SQL. Its rows are plain hashes, not records. The driver is the [`postgres`](https://crates.io/crates/postgres) crate.
- `/fortunes` renders `app/views/fortunes/index.html.slv` with Soli's template engine, which escapes by default.
- `app/controllers/echo_controller.sl` answers the WebSocket messages.
- TLS on port 8081 is `soli serve`'s own listener, with the mounted certificate.

## No kept responses

Soli keeps the HTML of a view rendered again with identical plain data. The view of `/fortunes` gets its rows in a `FortunesPage` object, and a view given an object is never kept, so each request renders the page. The cache of compressed bodies is turned off (`SOLI_COMPRESS_CACHE_MB=0`), so each response is compressed.

## Settings other than the defaults

| Setting | Value | Why |
|---|---|---|
| `--workers` | `nproc` | one worker per CPU the container gets |
| `SOLI_WS_WORKERS` | `0` | by default a quarter of the workers is set aside for WebSockets; here every worker serves both HTTP and WebSockets |
| `SOLI_WORKER_CONCURRENCY` | `256` | requests one worker holds at once, waiting ones included; the default, 32, caps the server far below the 32,000 connections of the delay profile |
| `SOLI_DB_POOL_SIZE` | `DATABASE_MAX_CONN` | one pool, shared by all the workers |
| `SOLI_COMPRESS` | `gzip` | compression is off by default |
| `SOLI_COMPRESS_CACHE_MB` | `0` | no compressed body is kept |
| `SOLI_MAX_CONNECTIONS` | `0` | the default cap, 20,000, is below what the profiles hold |
| `SOLI_BODY_BUDGET_PER_IP_BYTES` | `0` | by default one address may hold 32 MiB of request bodies at once, below what 4,096 connections from one address send; the cap on the total stays at its default, 128 MiB |
| `SOLI_WS_MAX_CONNECTIONS`, `SOLI_WS_MAX_CONNECTIONS_PER_IP` | `0` | the default caps are 10,000, and 64 for one address |
| `SOLI_WS_MAX_MESSAGES_PER_SEC` | `0` | by default a socket that sustains over 100 messages a second is closed |
| `SOLI_TLS_CERT`, `SOLI_TLS_KEY`, `SOLI_TLS_PORT` | the mounted pair, `8081` | the HTTPS listener |
