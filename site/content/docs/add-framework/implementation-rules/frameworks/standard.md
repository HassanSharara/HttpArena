---
title: Standard
seo_title: "Standard Mode Rules"
description: "Standard mode measures a framework in its default configuration, with no experimental flags, reflecting what developers get out of the box."
weight: 1
rules: standard
---

Standard mode (`mode: standard`, the default for a framework entry) uses the framework the way developers do in real applications: documented APIs, production-grade settings, and standard libraries. It measures what the framework gives you out of the box.

## Use framework-level APIs

If a framework provides a documented, high-level way to accomplish a task, the benchmark implementation **must** use it. Bypassing the framework to hand-roll a faster solution is not permitted. Documented means shown in the framework's documentation, API reference or official examples for the version the entry pins. Where a framework offers a second API that its documentation presents as trading features away for speed - a lite or raw mode beside the main one - using it makes the entry tuned. An API the framework documents for a kind of application, such as API-only controllers or minimal APIs, is not that.

{{< tabs items="Good,Bad" >}}

{{< tab >}}
```python
# Use the framework's built-in parameter binding
@app.get("/baseline")
def baseline(a: int, b: int):
    return str(a + b)
```
{{< /tab >}}

{{< tab >}}
```python
# Manually parse query string for speed
@app.get("/baseline")
def baseline(request):
    qs = request.url.query.encode()
    a = fast_parse_int(qs, b"a=")
    b = fast_parse_int(qs, b"b=")
    return custom_serialize(a + b)
```
{{< /tab >}}

{{< /tabs >}}

## Settings must be production-documented

Non-default configuration is allowed **only if the framework's or the runtime's own documentation recommends it for production**. That documentation is what the project publishes for its users: its documentation site, its README, its deployment guides. A setting that is only *described* somewhere - an API reference entry, a doc comment, a CHANGELOG line, a source comment, an answer in an issue - is not recommended for production, and neither is one documented as being for benchmarks.

Build options are settings too. A compile-time option the framework ships off and documents for benchmarking - a benchmark mode, or flags that strip logging, security headers or keep-alive limits - is not a production setting. Neither is profile-guided optimization (PGO) from a profile collected by running this benchmark's requests against the entry. The release build the framework documents (`--release`, `-O2`, its production profile) is.

**Allowed:**
- GC settings recommended in production deployment guides
- Worker/thread counts matching available CPU cores
- Connection pool sizes for the environment
- The framework's documented release build
- Switching request logging off, which [every entry does](/docs/add-framework/implementation-rules/all-entries/#keep-request-logging-off)
- Compiling for the instruction set of the CPU the server runs on (`-march=native`, `-C target-cpu=native`), as a JIT does

**Not allowed:**
- Undocumented flags found by reading framework source code
- Experimental or unstable options that trade safety for speed
- Settings that disable buffering, validation, or error handling
- Build options the framework ships off and documents for benchmarking, and profiles for profile-guided optimization trained on this benchmark's requests
- TCP_NODELAY, the order of TLS cipher suites, HTTP/2 stream and window limits, I/O buffer sizes, write backpressure (how much output a connection may queue before writes wait), and lending or reusing request body buffers, which stay at the framework's defaults whatever its documentation says
- An allocator written for benchmarking. Production allocators (mimalloc, jemalloc) are fine

## Released versions, used as released

The runtime, the framework and every library are released versions, used without patches: no preview, alpha, beta, release-candidate, nightly or snapshot build, no unreleased commit and no fork, however much faster it is. A version is released when its project publishes it as stable through its normal channel - a package registry, a tagged release, an official image without a pre-release tag. A version the project marks as a pre-release anywhere it publishes it - a pre-release tag or version suffix, a release flagged as a pre-release, a development status of alpha or beta - is a pre-release, whatever another channel says.

The framework is built the way it is released: no patches to its source, no fork, no copy changed for the benchmark. A fix the entry needs goes to the framework first, and the entry takes it with the release that ships it.

[Tuned](../tuned/#what-tuned-relaxes) entries may use pre-release versions and unreleased commits, still without patches.

## Use standard libraries and drivers

If the ecosystem has a well-established, production-grade library for a task (database driver, JSON serializer, template engine, TLS stack), use it: nothing hand-rolled in its place, no zero-copy JSON document, no ORM, and a library of the framework's own authors only if it is well-established on its own terms. Experimental or hand-rolled alternatives solely for benchmark performance are not permitted.

A library is well-established when it is the language's standard library, the one the language's major frameworks use by default, or one with a record of production use well beyond this framework and this entry: projects that depend on it, releases that predate the entry, and maintainers of its own.

Two tasks are decided here rather than by the exception below. JSON is serialized by the framework's own default serializer, the language's main one, or another well-established library the framework documents, and the whole body goes through it. A JSON document parsed from a request holds its own copy of every key and string: a zero-copy document, whose keys and strings are views of the request's bytes, saves the allocations the profile measures, and does not count as the document. Postgres is reached through an established driver - one written by the framework's authors counts only if it is established beyond the framework - with raw SQL: no ORM, even where the framework's documentation shows one - this overrides [Use framework-level APIs](#use-framework-level-apis). A client set up to pipeline queries beyond its defaults makes the entry tuned.

**Exception:** a library the framework's own authors publish beside it, bundled or recommended or not, counts only if it is well-established on its own terms. Any other library the framework bundles - shipped and documented as part of the framework - or officially recommends is acceptable. A feature of the framework itself is its API, and [Use framework-level APIs](#use-framework-level-apis) applies to it instead.

## Static files

The [static file rules](/docs/add-framework/implementation-rules/static-files/) bind every entry: the cache is the framework's own and follows the disk, pre-compressed files may be served, and a Standard entry compresses only through the framework's middleware or static file handler.

## Deployment-environment tuning

Adapting to the benchmark hardware is permitted, and exploiting it is not. These may follow the environment:
- Worker, process and acceptor counts, read from the CPUs the container gets when the server starts, never hard-coded
- One process per core on SO_REUSEPORT, where the runtime needs it to use every core
- The listen backlog
- Connection pool sizes
- Connection caps, raised to the connections the profiles hold, whatever the framework calls them
- Memory limits for the container
