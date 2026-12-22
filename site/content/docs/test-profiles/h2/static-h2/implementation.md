---
title: Implementation Guidelines
seo_title: "Static File Serving Benchmark (HTTP/2): Implementation Guide"
description: "Endpoint contract, request and response shapes, and the anti-cheat constraints a framework must satisfy for the HTTP/2 static file benchmark."
---
{{< type-rules standard="The [static file rules](/docs/add-framework/implementation-rules/static-files/) bind it: the cache is the framework's own, filled by requests and following the disk; compression comes only from the framework's middleware or static file handler; the pre-compressed `.br`/`.gz` files on disk may be served with the original's `Content-Type` and the matching `Content-Encoding`." tuned="The implementation is Standard's: the [static file rules](/docs/add-framework/implementation-rules/static-files/), the framework's own static file handler and its compression. May tune their configuration - cache sizes, compression level - and the framework's settings, HTTP/2 parameters included." engine="File contents are held across requests only in a cache the engine's published code provides, and that cache follows the disk - replacing a file must change the next response. Code in the entry's directory reads the file from disk on each request. Ranked separately from frameworks." infrastructure="Configuration is free, including sendfile, open_file_cache, mmap and in-memory caching - serving files fast from a tuned cache is the job. Pre-compressed .br/.gz variants may be served through the server's own mechanism (nginx gzip_static / brotli_static, Caddy precompressed). Bodies must come from the mounted static directory; a handler that synthesizes them is not serving files. HTTP/2 must be the server's own implementation, with stream and window tuning allowed. A replaced file is served within 30 seconds." >}}


Serves 20 static files of various types and sizes over HTTP/2 with TLS, simulating a realistic browser page load with multiplexed streams.

**Connections:** 256, 1,024
**Concurrent streams per connection:** 32

## Workload

The load generator ([h2load](https://nghttp2.org/documentation/h2load-howto.html)) requests 20 static files in a round-robin pattern across multiplexed streams. All requests include `Accept-Encoding: br;q=1, gzip;q=0.8`.

- **CSS** (5 files, 8–200 KB): `reset.css`, `layout.css`, `theme.css`, `components.css`, `utilities.css`
- **JavaScript** (5 files, 12–300 KB): `analytics.js`, `helpers.js`, `app.js`, `vendor.js`, `router.js`
- **HTML** (2 files, 55–120 KB): `header.html`, `footer.html`
- **Fonts** (2 files, 18–22 KB): `regular.woff2`, `bold.woff2`
- **SVG** (2 files, 15–70 KB): `logo.svg`, `icon-sprite.svg`
- **Images** (3 files, 6–45 KB): `hero.webp`, `thumb1.webp`, `thumb2.webp`
- **JSON** (1 file, 3 KB): `manifest.json`

Total payload: ~1242 KB across 20 files (~1143 KB compressible text + ~99 KB binary).

Pre-compressed versions (`.gz`, `.br`) are available on disk. See the [Static TLS compression section](/docs/test-profiles/h1/static-tls/implementation/#compression) for full compression rules.

## What it measures

- Static file serving throughput over HTTP/2
- HTTP/2 multiplexing efficiency with varied response sizes
- Content-Type handling for different file types
- File serving strategy efficiency - how well the framework moves bytes to the client (sendfile, readahead, buffer sizing, and its own caching where it has any)
- TLS overhead with realistic mixed payloads
- Compression efficiency (optional - reduces I/O at the cost of CPU)

## Expected request/response

```
GET /static/reset.css HTTP/2
```

```
HTTP/2 200 OK
Content-Type: text/css

(file contents)
```

```
GET /static/app.js HTTP/2
```

```
HTTP/2 200 OK
Content-Type: application/javascript

(file contents)
```

## How it differs from baseline-h2

| | Baseline (HTTP/2) | Static Files (HTTP/2) |
|---|---|---|
| Endpoint | Single `GET /baseline2` | 20 different `/static/*` URIs |
| Response size | ~2 bytes | 3–300 KB (varied) |
| Content types | `text/plain` | CSS, JS, HTML, fonts, SVG, WebP, JSON |
| h2load mode | Single URI | Multi-URI (`-i` flag, round-robin) |

## Only files under /data/static

The static handler must not serve anything from outside `/data/static`, whichever way the path is written. The rule and what validation sends are under [static-tls](/docs/test-profiles/h1/static-tls/implementation/#only-files-under-data-static).

## Parameters

| Parameter | Value |
|-----------|-------|
| Endpoint | 20 URIs under `/static/*` |
| Connections | 256, 1,024 |
| Streams per connection | 32 (`-m 32`) |
| Duration | 5s |
| Runs | 3 (best taken) |
| Load generator | h2load with `-i` (multi-URI) |
