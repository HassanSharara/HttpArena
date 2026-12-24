---
title: Implementation Guidelines
seo_title: "Static File Serving Benchmark (HTTP/1.1 + TLS): Implementation Guide"
description: "Endpoint contract, request and response shapes, and the anti-cheat constraints a framework must satisfy for the HTTP/1.1 + TLS static file benchmark."
---
{{< type-rules standard="The [static file rules](/docs/add-framework/implementation-rules/static-files/) bind it: the cache is the framework's own, filled by requests and following the disk; compression comes only from the framework's middleware or static file handler; the pre-compressed `.br`/`.gz` files on disk may be served with the original's `Content-Type` and the matching `Content-Encoding`. TLS must come from a standard stack (OpenSSL, BoringSSL, rustls, SChannel, JDK JSSE, etc.)." tuned="The implementation is Standard's: the [static file rules](/docs/add-framework/implementation-rules/static-files/), the framework's own static file handler and its compression. May tune their configuration - cache sizes, compression level - and the framework's settings, the TLS provider and its settings included." engine="File contents are held across requests only in a cache the engine's published code provides, and that cache follows the disk - replacing a file must change the next response. Code in the entry's directory reads the file from disk on each request." infrastructure="Configuration is free, including sendfile, open_file_cache, mmap and in-memory caching - serving files fast from a tuned cache is the job. Pre-compressed .br/.gz variants may be served through the server's own mechanism (nginx gzip_static / brotli_static, Caddy precompressed). Bodies must come from the mounted static directory; a handler that synthesizes them is not serving files. TLS must come from a standard stack (OpenSSL, BoringSSL, rustls, quictls) and every connection must complete a real handshake. A replaced file is served within 30 seconds." >}}

The Static Files over TLS profile serves 20 static files of mixed type and size over HTTP/1.1 + TLS on a dedicated port, approximating a realistic page load over an encrypted connection.

**This profile is reference-only for framework and engine entries** - it is measured and shown on the board, but not part of their composite score. It is scored for infrastructure entries, for which serving files is the job.

**Connections:** 1,024

## How it works

1. The framework serves the 20 files from `/data/static/`
2. The framework listens on **port 8081** with HTTPS, serving HTTP/1.1 (see ALPN below)
3. The load generator ([wrk](https://github.com/wg/wrk)) requests the 20 files in a round-robin pattern using the Lua rotation script `requests/static-rotate.lua`, over `https://`
4. All requests include `Accept-Encoding: br;q=1, gzip;q=0.8`

The 20 files:

- **CSS** (5 files, 8–200 KB): `reset.css`, `layout.css`, `theme.css`, `components.css`, `utilities.css`
- **JavaScript** (5 files, 12–300 KB): `analytics.js`, `helpers.js`, `app.js`, `vendor.js`, `router.js`
- **HTML** (2 files, 55–120 KB): `header.html`, `footer.html`
- **Fonts** (2 files, 18–22 KB): `regular.woff2`, `bold.woff2`
- **SVG** (2 files, 15–70 KB): `logo.svg`, `icon-sprite.svg`
- **Images** (3 files, 6–45 KB): `hero.webp`, `thumb1.webp`, `thumb2.webp`
- **JSON** (1 file, 3 KB): `manifest.json`

Total payload: ~1242 KB across 20 files (~1143 KB compressible text + ~99 KB binary). Brotli-compressed total: ~219 KB for the text; ~318 KB across all 20 files, since the five binary ones ship no pre-compressed twin.

Pre-compressed versions of all text files (`.gz` at level 9, `.br` at level 11) are available in the `data/static/` directory alongside the originals.

## Compression

Compression is **optional**. On framework entries, standard or tuned, it must come from the framework's standard middleware or built-in static file handler - no handmade compression code. A tuned entry may configure that compression, such as its level. Engine and infrastructure entries may compress any way they like. Serving the pre-compressed `.br`/`.gz` files already on disk is allowed for every entry type. The type rules at the top of this page and [Static Files](/docs/add-framework/implementation-rules/static-files/) have the details.

Whatever an entry serves, the cache behind it has to follow the disk: replace a file and the next response must carry the new bytes. Validation checks this.

## Port, ALPN, and certificates

- **Port**: 8081 (distinct from 8080 plaintext and 8443 which is dedicated to HTTP/2 / HTTP/3 profiles), shared with the `json-tls` and `8gbit` profiles
- **ALPN**: a client that offers only `http/1.1` gets HTTP/1.1, with `http/1.1` selected or no ALPN in the answer; a client that offers none, as wrk, gets HTTP/1.1 too. Advertising `h2` as well is allowed.
- **Certificates**: the same PEM files used by `json-tls` / `baseline-h2` / `static-h2`, mounted at `/certs/server.crt` and `/certs/server.key`. Frameworks typically read them via environment variables (`TLS_CERT`, `TLS_KEY`) or a hardcoded path, same pattern as the other TLS tests.

## Only files under /data/static

The static handler serves the files in `/data/static` and nothing else on the disk. A request whose path climbs out of it - `../` written plainly, percent-encoded once or twice, with a backslash, as an overlong UTF-8 dot or slash - or that names an absolute path must not get a file from outside it: answer 400, 403 or 404, or redirect. Validation sends these requests and fails the entry if any of them returns the dataset, the TLS private key under `/certs`, `/proc/version` or `/etc/passwd`.

## What it measures

- Static file serving throughput and correct `Content-Type` handling across file types
- File serving strategy - how well the framework moves bytes to the client (sendfile, readahead, buffer sizing, and its own caching where it has any)
- Compression efficiency (optional - fewer bytes on the wire, at a CPU cost unless the pre-compressed files are served)
- **TLS handshake cost amortized over keep-alive** - connections are long-lived at 1,024 concurrent
- **Record framing overhead on large payloads** - multi-hundred-KB responses span many TLS records, unlike the small JSON bodies of `json-tls`
- **Symmetric cipher throughput** - AES-GCM / ChaCha20-Poly1305 on the hot path, dominated by bulk encryption of file bodies

## Expected request/response

```
GET /static/reset.css HTTP/1.1
Host: localhost:8081
Accept-Encoding: br;q=1, gzip;q=0.8
```

```
HTTP/1.1 200 OK
Content-Type: text/css
Content-Encoding: br

(compressed file contents)
```

Or without compression:

```
HTTP/1.1 200 OK
Content-Type: text/css

(file contents)
```

## Parameters

| Parameter | Value |
|-----------|-------|
| Endpoint | 20 URIs under `/static/*` |
| Transport | HTTP/1.1 over TLS |
| Port | 8081 |
| ALPN | `http/1.1` |
| Connections | 1,024 |
| Pipeline | 1 |
| Duration | 5s |
| Runs | 3 (best taken) |
| Load generator | wrk + `requests/static-rotate.lua` |
| Certificates | mounted at `/certs/server.crt` + `/certs/server.key` |
