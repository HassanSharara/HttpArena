---
title: Implementation Guidelines
seo_title: "Static File Serving Benchmark (HTTP/3): Implementation Guide"
description: "Endpoint contract, request and response shapes, and the anti-cheat constraints a framework must satisfy for the HTTP/3 static file benchmark."
---
{{< type-rules standard="The [static file rules](/docs/add-framework/implementation-rules/static-files/) bind it: the cache is the framework's own, filled by requests and following the disk; compression comes only from the framework's middleware or static file handler; the pre-compressed `.br`/`.gz` files on disk may be served with the original's `Content-Type` and the matching `Content-Encoding`." tuned="The implementation is Standard's: the [static file rules](/docs/add-framework/implementation-rules/static-files/), the framework's own static file handler and its compression. May tune their configuration - cache sizes, compression level - and the framework's settings, QUIC parameters included." engine="File contents are held across requests only in a cache the engine's published code provides, and that cache follows the disk - replacing a file must change the next response. Code in the entry's directory reads the file from disk on each request. Ranked separately from frameworks." infrastructure="Configuration is free, including sendfile, open_file_cache, mmap and in-memory caching - serving files fast from a tuned cache is the job. Pre-compressed .br/.gz variants may be served through the server's own mechanism (nginx gzip_static / brotli_static, Caddy precompressed). Bodies must come from the mounted static directory; a handler that synthesizes them is not serving files. QUIC and HTTP/3 must come from the server's own implementation or a standard library it is built against, with QUIC parameter tuning allowed. A replaced file is served within 30 seconds." >}}


The HTTP/3 Static Files profile serves 20 static files of various types over QUIC, simulating a browser loading page assets over HTTP/3.

**Connections:** 64

## How it works

1. The load generator ([h2load-h3](/docs/load-generators/h3/h2load-h3/)) connects over HTTP/3 (QUIC) on port 8443
2. Cycles through 20 URIs from `requests/static-h2-uris.txt` (same file set as the HTTP/2 static test)
3. All requests include `Accept-Encoding: br;q=1, gzip;q=0.8`
4. Each request fetches a different static file - CSS, JavaScript, HTML, fonts, SVGs, WebP images, and JSON
5. The server returns file contents with the correct `Content-Type`, optionally compressed

## What it measures

- **HTTP/3 static asset serving** - mixed content types and sizes over QUIC
- **QUIC multiplexing** - how well the framework handles varied concurrent requests
- **Content-Type handling** - correct MIME type mapping across file types
- **Compression efficiency** (optional) - reduces payload size at the cost of CPU

## Static files

20 files (~1242 KB total, ~1143 KB compressible text + ~99 KB binary):

| Type | Files | Examples |
|------|-------|---------|
| CSS | 5 | `reset.css`, `layout.css`, `theme.css` |
| JavaScript | 5 | `app.js`, `vendor.js`, `router.js` |
| HTML | 2 | `header.html`, `footer.html` |
| Fonts | 2 | `regular.woff2`, `bold.woff2` |
| SVG | 2 | `logo.svg`, `icon-sprite.svg` |
| WebP | 3 | `hero.webp`, `thumb1.webp`, `thumb2.webp` |
| JSON | 1 | `manifest.json` |

Pre-compressed versions (`.gz`, `.br`) are available on disk. See the [Static TLS compression section](/docs/test-profiles/h1/static-tls/implementation/#compression) for full compression rules.

## Expected request/response

```
GET /static/logo.svg HTTP/3
```

```
HTTP/3 200 OK
Content-Type: image/svg+xml

(file contents)
```

## Only files under /data/static

The static handler must not serve anything from outside `/data/static`, whichever way the path is written. The rule and what validation sends are under [static-tls](/docs/test-profiles/h1/static-tls/implementation/#only-files-under-data-static).

## Parameters

| Parameter | Value |
|-----------|-------|
| Endpoint | 20 URIs under `/static/*` |
| Connections | 64 |
| Streams per connection | 64 (`-m 64`) |
| Threads | 64 (`H3THREADS`) |
| Duration | 5s |
| Runs | 3 (best taken) |
| Load generator | h2load-h3 (`--alpn-list=h3 -i …`) |
| Port | 8443 (TLS + QUIC) |
