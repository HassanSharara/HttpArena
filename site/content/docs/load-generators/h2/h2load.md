---
title: h2load
seo_title: "h2load: HTTP/2 Load Generator"
description: "h2load from the nghttp2 project drives every HTTP/2 profile in HttpArena, with configurable concurrent streams per connection."
---

[h2load](https://nghttp2.org/documentation/h2load-howto.html) is part of the nghttp2 project and drives every HTTP/2 profile: `baseline-h2`, `static-h2`, `baseline-h2c`, `json-h2c`, `unary-grpc`, `unary-grpc-tls`, `gateway-64` and `production-stack`. It supports HTTP/2 multiplexing with configurable concurrent streams per connection.

## Installation

The benchmark needs h2load 1.69.0 or newer. In older versions, a client whose TLS handshake is still running when `-D` ends never stops: the run lasts until the harness kills it after 45 seconds, and has no result.

There is nothing to install. When `h2load` is missing or too old, `benchmark.sh` uses the native `h2load-h3` in HTTP/2 mode if that one is new enough, and otherwise builds and runs the `docker/h2load.Dockerfile` image. The log names the client it picked.

Do not install the `nghttp2-client` package on Ubuntu 24.04 or 26.04 for this: they ship 1.59 and 1.68. To run h2load yourself, build the image:

```bash
docker build -t h2load:1.69.0 -f docker/h2load.Dockerfile docker
```

`H2LOAD` and `H2LOAD_CMD` overrides are checked as well. One that is too old fails the run and is never replaced by another client.

## How it's used

For `baseline-h2`:

```bash
h2load https://localhost:8443/baseline2?a=1&b=1 -c 256 -m 100 -t 64 -D 5s
```

| Flag | Description | Value |
|------|-------------|-------|
| `-c` | Number of connections | per profile, e.g. 256 or 1,024 |
| `-m` | Max concurrent streams per connection | 100 for baseline and gRPC, 32 for the multi-URI profiles, 16 for production-stack reads |
| `-t` | Threads | 64 (`H2THREADS`) |
| `-D` | Duration | 5s |
| `-i` | URI list file, rotated per request | multi-URI profiles (`static-h2`, `json-h2c`, `gateway-64`, `production-stack`) |
| `-p h2c` | Cleartext HTTP/2 with prior knowledge | `baseline-h2c`, `json-h2c` |

## Status codes

h2load reports how many requests `succeeded`, answered 2xx or 3xx, and how many `failed`: answered with another status, or not answered at all because the stream broke off, which it also counts as `errored`. It prints the answers by status class as well. A run with any `errored` or `timeout` request is rejected, since those have no answer to judge. The answers are held to the [rule for answers that are not 2xx](/docs/load-generators/#answers-that-are-not-2xx), and requests per second counts the 2xx alone. A failed answer whose status h2load puts in none of its classes (600 and up, or none) is recorded as a 5xx.

A gRPC call that ends in an error `grpc-status` is still an HTTP 200, so it counts as a 2xx here.

## Why h2load?

gcannon is HTTP/1.1 only (by design - it uses raw request templates and io_uring for maximum throughput). h2load handles TLS negotiation, ALPN, HPACK header compression, and HTTP/2 stream multiplexing natively.
