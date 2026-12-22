---
title: Validation
seo_title: "Static File Serving Benchmark (HTTP/1.1 + TLS): Validation Checks"
description: "The correctness checks validate.sh runs against the HTTP/1.1 + TLS static file benchmark before a framework's results are accepted."
---

The following checks are executed by `validate.sh` for every framework subscribed to the `static-tls` test. All of them go over HTTPS on port 8081.

## ALPN negotiates HTTP/1.1

```
curl -sk --http1.1 https://localhost:8081/static/reset.css
```

The response must report `http_version = 1.1`. A framework that advertises only `h2` on port 8081, or that refuses HTTP/1.1 clients, fails this check.

## Content-Type headers

Verifies correct `Content-Type` headers for representative file types:

- `GET /static/reset.css` - expects `Content-Type: text/css`
- `GET /static/app.js` - expects `Content-Type: application/javascript`
- `GET /static/manifest.json` - expects `Content-Type: application/json`

Note: `text/javascript` is accepted as equivalent to `application/javascript` per RFC 9239.

## File size verification (uncompressed)

Requests all 20 static files **without** `Accept-Encoding` and compares the response size against the actual file size on disk. All 20 files must match exactly. This ensures the server returns uncompressed content when no compression is requested.

`reset.css`, `layout.css`, `theme.css`, `components.css`, `utilities.css`, `analytics.js`, `helpers.js`, `app.js`, `vendor.js`, `router.js`, `header.html`, `footer.html`, `regular.woff2`, `bold.woff2`, `logo.svg`, `icon-sprite.svg`, `hero.webp`, `thumb1.webp`, `thumb2.webp`, `manifest.json`

## Compression verification

Requests all 20 static files **with** `Accept-Encoding: br;q=1, gzip;q=0.8` and checks:

- If the server returns a `Content-Encoding` header (br or gzip), the decompressed response size must match the original file size on disk
- If the server does not compress a file, it is counted as skipped (not a failure - compression is optional)

**PASS** if all compressed files decompress to the correct size. **SKIP** if the server does not compress any files. **FAIL** if any compressed file decompresses to the wrong size.

## 404 for nonexistent file

Sends `GET /static/nonexistent.txt` and verifies the server returns **HTTP 404**.

## Files follow the disk

While the server is running, a file in the mounted static directory is replaced with different bytes of exactly the same length, and the server must serve the new bytes within 2 seconds. This runs twice:

- `hero.webp`, requested without compression
- `app.js`, requested with `Accept-Encoding: br;q=1, gzip;q=0.8` - its `.br` and `.gz` twins are replaced as well, so a cache of pre-compressed variants cannot hide the change

Afterwards the original file is put back and must be served again. This is the check a copy taken at startup cannot pass: reading the files once and answering from memory satisfies every size and content-type check above, but not this one. Because the replacement has the same length, a cache that only compares file sizes does not pass either.

Infrastructure entries get 30 seconds instead of 2, since their rules explicitly allow a tuned file cache.

## Path traversal

Sends 114 requests that try to reach files outside `/data/static`, each on its own connection and with the path exactly as written: an HTTP client would resolve the dot segments before sending them.

- `../` in 24 forms, each aimed at four files: `/data/dataset.json`, `/certs/server.key`, `/proc/version` and `/etc/passwd`. The forms are plain, percent-encoded (`%2e%2e/`, `..%2f`, `.%2e/`), encoded twice (`%252e%252e/`), with a backslash (`..\`, `..%5c`), as an overlong UTF-8 or `%u` dot or slash (`%c0%ae%c0%ae/`, `..%c0%af`, `%u002e%u002e/`), past a filter that strips `../` once (`....//`), and with a path parameter or a NUL in the way (`..;/`, `..%00/`)
- absolute paths, which a path join takes over from the root: `/static//etc/passwd`, `/static/%2fetc%2fpasswd`
- dot segments around a real file, `/static/reset.css/../../dataset.json`, and a NUL ahead of a harmless suffix, `/static/../dataset.json%00.css`
- the files' own paths, `/dataset.json` and `/certs/server.key`, which a web root wider than `/data/static` serves without any traversal
- the absolute form, `GET https://localhost:8081/static/../dataset.json`

No request offers a compression, so files come back as they are on disk, and the check fails if any response contains one of the four files. A 400, 403 or 404, a redirect or a closed connection all pass. `/static/reset.css` is fetched before and after: the check cannot run without it, and a request that takes the server down fails it.

```
PASS [static-tls refuses path traversal] (114 requests: ../ in 24 encodings, absolute and direct paths; nothing from outside /data/static came back)
```

## TLS checks

This profile's TLS listener on port 8081 also goes through the shared TLS checks. The certificate must be the one the harness mounted, the connection must negotiate TLS 1.3 with an AEAD cipher, and ALPN must not name a protocol the client did not offer. They are documented once, under [json-tls validation](../json-tls/validation/#tls-checks).
