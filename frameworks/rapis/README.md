# Rapis on Granian

This HTTP/1.1 entry uses the published Rapis 0.2.0 package. It runs in
[Tuned mode](https://http-arena.com/docs/add-framework/implementation-rules/frameworks/tuned/)
because [Rapis 0.2.0](https://github.com/sheptalo/rapis/releases/tag/0.2.0)
is marked as a pre-release. The tier is Experimental pending public evidence
of production use outside the project.

## Configuration

- Both Granian listeners run the same RSGI application with one worker per
  available CPU so that both HTTP and HTTPS can use the container's CPU set.
- HTTP binds to `0.0.0.0:8080` so clients can reach all loopback addresses.
  Granian's per-worker `--backpressure` is 32,768 to accommodate a million
  open connections across 64 workers with room for uneven distribution.
- HTTPS binds to `0.0.0.0:8081` with the mounted certificate and key.
  A per-worker limit of 2,048 leaves room for unevenly distributed
  keep-alive connections in the 4,096-connection JSON TLS workload.
  Granian serves `/static` directly from the mounted `/data/static` directory.
- Rapis uses `MsgSpecParser` for query parameters and its default JSON
  serializer for responses. The router for `GET /json/{count}` uses Rapis
  `GZipMiddleware(minimum_size=0)` so even one item is compressed when the
  client accepts gzip. Other routes return their original bytes.

Rapis declares the status, headers and byte body and serializes JSON.
Its response type does not accept a file or stream, so the
[response completeness flag](https://http-arena.com/docs/scoring/completeness/#the-four)
is false.
