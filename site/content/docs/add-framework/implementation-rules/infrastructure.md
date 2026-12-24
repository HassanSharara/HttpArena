---
title: Infrastructure
seo_title: "Infrastructure Entry Rules"
description: "Rules for infrastructure entries: reverse proxies and static-file servers such as nginx, Caddy and h2o, run without an application framework layer and ranked separately."
weight: 3
rules: infrastructure
---

Infrastructure entries (`type: infrastructure`) are reverse proxies and static-file servers - nginx, Caddy, h2o and the like - run without an application framework layer. Like engines, they are not frameworks and are ranked separately.

## What qualifies

Reverse proxies, standalone static-file servers and edge servers used purely as a proxy are infrastructure.

- Reverse proxies terminating TLS and forwarding upstream (nginx, Caddy, h2o)
- Standalone static-file servers
- Edge servers used purely as a proxy in front of an application

Something that embeds one of these servers but ships application code on top of it is not an infrastructure entry - `openresty`, `ngx-php` and `frankenphp` are not - and [Deciding the type](/docs/add-framework/implementation-rules/#deciding-the-type) says which type it is.

## Rules

An infrastructure entry meets each profile's contract and passes validation through the server's own request handling, with TLS from a standard stack, the handshake inside QUIC included.

- Must implement the endpoint spec correctly and pass the validation suite
- The rules for [every entry](/docs/add-framework/implementation-rules/all-entries/) apply: pinned sources, the entry's code in the repository, the mounted inputs, every response computed for its request, every request treated the same
- The server is a release, a pre-release, or an unreleased commit on its project's main branch or a release branch. A commit of an unmerged pull request is not the project's server yet
- TLS comes from a standard stack (OpenSSL, BoringSSL, rustls, quictls, Go's crypto/tls and the like): the library does the handshake, and the records are protected by the library or by the kernel (kTLS). A record layer of the server's own, even one that calls the library's ciphers, is not a standard stack. Over QUIC the handshake is the library's and the packets are the server's own QUIC implementation or one it builds on
- No other restrictions on configuration
- Where a profile's box states no infrastructure rule, its engine rule applies
- Ranked separately from framework entries: its own composite, its own normalization pool
- A handler module written specifically for the benchmark is allowed - that is how a server without an application layer answers `/baseline11` and `/json/{count}` at all - but it must be a module loaded by the server, not a replacement for it. Every request goes through the server's own request handling: nothing switches on a separate parser, a separate response writer or any other lane of its own for the benchmark's routes, whether the switch is in the module or in the server

## Scored profiles

Infrastructure is scored on eight profiles, the ones a server can answer without an application framework behind it.

| Category | Profiles |
|---|---|
| Connection | Baseline, Short-lived |
| Workload | JSON TLS, Static TLS |
| HTTP/2 | Baseline, Static |
| HTTP/3 | Baseline, Static |

Everything else - async, the latency profiles, 8gbit, the database profiles, h2c, gRPC, WebSocket and the gateway stacks - is displayed as reference data where an entry has it, but does not count toward the infrastructure composite.

Static TLS is scored here and nowhere else: it is reference-only for frameworks and engines, but serving files is exactly what a static-file server is for.
