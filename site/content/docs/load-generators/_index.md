---
title: Load Generators
seo_title: "Load Generators"
description: "HttpArena drives each transport with a purpose-built load generator. An overview of gcannon, wrk, zrk, h2load and h2load-h3, and when each is used."
toc: false
weight: 3
---

HttpArena uses a different load generator for each transport / workload.

{{< cards >}}
  {{< card link="h1" title="HTTP/1.1" subtitle="gcannon (io_uring) for most tests, wrk for the TLS static and JSON profiles, zrk for the fixed-rate profiles." icon="lightning-bolt" >}}
  {{< card link="h2" title="HTTP/2" subtitle="h2load - nghttp2's load generator with TLS and stream multiplexing." icon="globe-alt" >}}
  {{< card link="h3" title="HTTP/3" subtitle="h2load-h3 - nghttp2 + ngtcp2 for QUIC-based HTTP/3 benchmarks." icon="globe-alt" >}}
  {{< card link="ws" title="WebSocket" subtitle="gcannon --ws - io_uring WebSocket echo driver reusing the HTTP/1.1 engine with a frame-aware send/recv loop." icon="globe-alt" >}}
{{< /cards >}}

## Answers that are not 2xx

One rule holds for every load generator and every profile:

- **Requests per second counts 2xx answers only**, over the run's measured duration. An answer with any other status - a redirect, a 404, a 503 - is not a request served.
- **A run in which more than 0.1% of the answers are not 2xx is rejected.** The best of the other runs is kept as usual; a test in which every run is rejected has no result.

The harness applies the rule after every run, to the answers the generator counted by status class, so a server gets the same verdict whichever generator its profile uses. On the fixed-rate profiles it covers the rate the score's rate factor is taken from, and `rate_ratio`; CPU per request divides by the 2xx answers too. The share is `MIN_2XX_SHARE` in `scripts/lib/common.sh`, 0.999; at 1, any answer that is not 2xx rejects the run. What each generator tells apart:

| Generator | Status classes | Notes |
|---|---|---|
| [gcannon](/docs/load-generators/h1/gcannon/#status-codes) | 2xx, 3xx, 4xx, 5xx | On CON-1M a step with any answer that is not 2xx fails, so the window a row reports has none. The WebSocket profiles count echoed frames. |
| [wrk](/docs/load-generators/h1/wrk/#status-codes) | 4xx and 5xx as one count, recorded as 5xx | A 3xx counts as a 2xx: wrk does not tell them apart. |
| [zrk](/docs/load-generators/h1/zrk/#the-validity-gate) | 2xx, 3xx, 4xx, 5xx | |
| [h2load](/docs/load-generators/h2/h2load/#status-codes), [h2load-h3](/docs/load-generators/h3/h2load-h3/#status-codes) | 2xx, 3xx, 4xx, 5xx | A gRPC call that ends in an error `grpc-status` is still an HTTP 200. |

A request that got no answer at all - a connection or stream that broke off, a timeout - is outside this rule. h2load rejects a run with any.
