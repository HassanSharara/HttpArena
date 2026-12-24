# Bootgly

A dependency-free PHP 8.4+ framework with its own non-blocking HTTP server (HTTP Server CLI),
router, middlewares and async PostgreSQL driver — all in pure PHP, no extensions required.

https://github.com/bootgly/bootgly
https://bootgly.com

## Stack

- **Language:** PHP 8.6 (native `Io\Poll` event loop via `Bootgly\WPI\Events\Poll`)
- **Engine:** Bootgly HTTP Server CLI (one worker per core, single multi-listener server)
- **Image:** `php:8.6-cli-bookworm` with the framework, Console/Web platforms, and production `zz-bootgly.ini` (`memory_limit=1G` override for `CON-1M`) copied from the pinned official `bootgly/bootgly.kit` image, plus this entry's project baked into `projects/`

## Endpoints

| Endpoint | Method | Description |
|----------|--------|-------------|
| `/pipeline` | GET | Returns `ok` (plain text) |
| `/baseline2` | GET | Sums the query parameter values (HTTP/2 on :8443 and h2c on :8082) |
| `/baseline11` | GET | Sums the query parameter values (`baseline`, `limited-conn`, `latency-1m`, `latency-10k`, `connections-1m`, `uneven-con`) |
| `/baseline11` | POST | Sums the query parameters + the request body (Content-Length or chunked) |
| `/json?k={k}` | POST | Dynamic JSON round-trip on :8080: parses arbitrary JSON in object mode (`stdClass`), reverses and right-rotates every array by `k mod n`, and serializes back (`400` on invalid JSON) |
| `/json/{count}?m=N` | GET | First `count` dataset items with `total = price × quantity × m`; gzip through the `Compression` middleware when asked |
| `/async-db?min=X&max=Y&limit=N` | GET | Price-range query on PostgreSQL through the async `Database` response resource |
| `/fortunes` | GET | Reads all `fortune` rows from PostgreSQL, appends the runtime row, sorts ordinally by message and renders `views/fortunes.template.php` through `Response->View` |
| `/echo` | POST | Returns the request body verbatim (`application/octet-stream`) |
| `/static/{file}` | GET, HEAD | Files from the mounted `/data/static`, served by the Web platform's `Statics` handler (`precompressed: true`, bounded per-worker LRU cache with per-request live disk validation, 404 when missing) |
| `/ws` | GET (upgrade) | WebSocket echo on :8080: each text or binary message comes back as it arrived |
| `/spec` | GET, HEAD, POST, OPTIONS | Compliance route on :8080, :8443 and :8082: `spec ok` (plain text), the POST body verbatim, `Allow` on OPTIONS |
| `/spec/headers` | GET, POST | Every request header as the server stored it, one `Name: Value` line per value |
| `/parse` | POST | Resilience parser-differential route: inflates `gzip`/`deflate` via the `Decompression` middleware and parses JSON, `x-www-form-urlencoded`, and `multipart/form-data` bodies via `$Request->fields` / `$Request->files` |

The project lives in `projects/HttpArena/`: `HttpArena.Project.php` boots a single multi-listener
server, `router/HttpArena.SAPI.php` holds the routes and `configs/database/` maps `DATABASE_URL`
and `DATABASE_MAX_CONN` (split across the workers' pools). One master and one shared pool of
workers serve all four listeners via `Configs(Listeners:)`: :8080 (HTTP/1.1 + prior-knowledge h2c),
:8082 (HTTP/2-only h2c via `Protocols::HTTP2`), and, when `/certs` is mounted, :8081 (HTTPS
HTTP/1.1-only via `Protocols::HTTP1`) and :8443 (HTTPS
ALPN `h2`, `http/1.1`). On PHP 8.6, workers automatically run `Bootgly\WPI\Events\Poll` (`epoll`
via native `Io\Poll`) with `maxConnections: 0` (bounded by `RLIMIT_NOFILE` via `$Event->capacity`)
and `connectionIdleTimeout: 120` for high-concurrency held-connection profiles (`connections-1m`,
`uneven-con`). `static`
is a link to `/data/static`, the folder the `Statics` handler is jailed to (`precompressed: true`
with the handler's bounded per-worker LRU cache and default per-request disk revalidation). `/ws`
upgrades the connection on the HTTP server's own port to a WebSocket session of an `Upgrade`
endpoint (the framework's own handshake, session engine and frame codec, with its default limits);
the endpoint is built at the top of the router file, before the workers fork.
