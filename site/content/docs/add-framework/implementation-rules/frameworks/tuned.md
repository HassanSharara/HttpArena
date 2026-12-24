---
title: Tuned
seo_title: "Tuned Mode Rules"
description: "Tuned mode changes how the framework and its runtime are configured and built, nothing else: the endpoints are implemented exactly as Standard requires."
weight: 2
rules: tuned
---

Tuned mode (`mode: tuned`) changes how the framework and its runtime are configured and built - nothing else. The endpoints are implemented exactly as [Standard](../standard/) requires: the same framework APIs, the same JSON library and serializer, the same template engine, compression, static file handler, gRPC and WebSocket code. A tuned entry gains only what configuration gives the framework, never anything in the test's implementation. Tuned entries are marked with a ring on the leaderboard and shown alongside standard ones.

## What Tuned relaxes

Tuned relaxes three Standard rules and no others: production-documented settings, the build options in that rule, and the release requirement.

- [Settings must be production-documented](../standard/#settings-must-be-production-documented): a tuned entry may configure the framework and its runtime beyond what their production documentation recommends, including the settings Standard keeps at their defaults.
- The build options in that rule: build options the framework ships off by default, and profile-guided optimization (PGO), including profiles trained on this benchmark's requests.
- The release requirement of [Released versions, used as released](../standard/#released-versions-used-as-released): pre-release versions of the runtime, the framework and its libraries, and unreleased commits on their project's main branch or a release branch. A commit of an unmerged pull request is neither. The framework is still used as its project publishes it - no patches, no fork.

Every other Standard rule binds a tuned entry as it binds a standard one.

## What configuration covers

A tuned entry may change the settings of the framework, its runtime and the libraries its Standard implementation uses.

- Settings and flags of the framework and its runtime, experimental or unstable ones and framework-specific performance flags included
- Worker, thread-pool and event-loop configuration
- Buffer sizes, socket options, keep-alive and connection limits, timer granularity and poll intervals
- HTTP/2 and QUIC parameters, the TLS provider and its settings, cipher order included
- GC and memory settings, as long as the collector runs: no collector that never collects (Epsilon, `GOGC=off`), and no setting that puts collection off past a measured run
- Production allocators (mimalloc, jemalloc); an allocator written for benchmarking is not configuration
- The settings of the libraries the Standard implementation uses: a compression level, a database driver's pool and options, a template engine's caching

## What is not allowed

Nothing in a tuned entry's endpoint code goes beyond what Standard allows, and nothing pre-computes or caches a response.

- **Anything in the endpoints' code that Standard does not allow**: another JSON library, a zero-copy document, a serializer, emitter, parser or codec written for the entry, compression by hand, a static file handler or cache of the entry's own, batching or framing of the entry's own, bypassing the framework's router or its request and response APIs.
- **Pre-computed response bodies and response caching**: as for [every entry](/docs/add-framework/implementation-rules/all-entries/#compute-every-response). Upstream data is cached only where a profile calls for it: the cache-aside reads of Production Stack. Its JWT verification is never cached, and the database profiles query the database on every request.

## When to choose Tuned

Choose Tuned when the entry needs configuration, a build option or a version that Standard does not allow. Its code stays the code a standard entry would have.
