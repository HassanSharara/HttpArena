---
title: Static Files
seo_title: "Static File Rules"
description: "How every entry serves the static profiles: file contents in memory only through the server's own static file handling, a cache that follows the disk, pre-compressed files for every type, and how each mode may compress."
weight: 4
rules: all
rules_profiles: static-tls static-h2 static-h3
---

These rules bind every entry on the static profiles - Static TLS, and Static over HTTP/2 and HTTP/3 - whatever its type and mode. Each profile's box adds its own.

## The cache is the server's own, and follows the disk

An entry may serve file contents out of memory only from a cache that is the server's own and follows the disk. Caching is not the thing being excluded - the operating system caches these files anyway, and after the first read the bytes are in RAM whatever the entry does.

**The cache must be the server's own.** For a framework entry that is the framework's documented static file handler; for an engine, the static file handling its published code provides. Whatever caching and invalidation that handler comes with is fine, as long as requests fill it and it follows the disk (below) - if it passes validation it counts, and what it does internally is its business. What is not allowed is a cache assembled in the entry: reading the directory into a map at startup, holding pre-loaded buffers, mapping the files by hand. Moving that code behind a function name does not change what a user of the server actually gets, and what a user gets is what these numbers are meant to report. Where the server has no static file handling, the entry reads the file from disk on each request.

**The cache must follow the disk.** Replace a file and the next response must carry the new bytes. Nothing fills the cache ahead of the requests either, not even the server's own: no file is read at startup to warm it. A cache that is filled once and never revalidated is serving something the filesystem no longer contains, which is not serving files - it is replaying them.

Memory-mapping sits on the same footing. It is fine when the server's static handler does it and the mapping tracks the file; it is not fine when the entry maps the directory at startup and serves whatever it captured, because a mapping keeps pointing at the inode it was opened on and files are normally changed by being replaced.

Infrastructure entries (reverse proxies and static-file servers) are exempt from the first requirement: configuring a cache is the job that tier is measuring. Their cache follows the disk within 30 seconds.

## Pre-compressed files and compression

Every entry may serve the pre-compressed files beside the originals, and a framework entry compresses at run time only through the framework's standard middleware or static file handler. Compression is optional but recommended: all static file requests include `Accept-Encoding: br;q=1, gzip;q=0.8`, and entries that compress naturally benefit from reduced I/O.

Pre-compressed files (`.gz`, `.br`) are available on disk alongside the originals, and **serving them is allowed for every entry type**. Use the server's own feature where it has one (e.g. Nginx `gzip_static`/`brotli_static`, ASP.NET `MapStaticAssets`, Hono `serveStatic({ precompressed: true })`); where it has none, select the variant in the entry off `Accept-Encoding`. Those bytes already exist on disk, so choosing one is a file read, not compression. The response must carry the original file's `Content-Type` and the matching `Content-Encoding`, and the variants follow the disk like the originals.

Compressing at run time is where the types differ. A **framework** entry, standard or tuned, compresses only through the framework's standard middleware or built-in static file handler (e.g. Nginx `gzip on`, ASP.NET response compression middleware, Express `compression()` middleware): no handmade compression code. A tuned entry may configure that compression - its level, the library build it links. An engine or infrastructure entry may compress any way it likes. The cache rules above bind all of them.
