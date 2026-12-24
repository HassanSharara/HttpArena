---
title: Frameworks
seo_title: "Framework Entry Rules and Maturity Tiers"
description: "How framework entries are grouped into the Flagship, Emerging and Experimental tiers, and what each tier requires of a submission."
weight: 1
rules: framework
---

Framework entries are servers applications are written against that do the application's HTTP work for it. The next four sections say what makes one, in every tier and mode.

## HTTP work

A framework implements HTTP itself and does the application's HTTP work - routing, request parsing and response building - and a server that leaves any of the three to the application is an engine.

> **It implements HTTP itself** - parse the request line, headers and body, frame the response, and handle keep-alive, chunked bodies and fragmented reads correctly. It must pass the validation suite on its own, not by leaning on something in front of it. The application server a framework is deployed on counts as its own - gunicorn and uvicorn for Python frameworks, Puma for Rails - as long as nothing else stands in front of it, apart from the proxy the gateway profiles require.

> **It does the application's HTTP work** - it routes each request to its handler, hands the handler the request already parsed, and frames the response from the status, headers and body the handler gives it rather than from bytes the handler writes. A server that leaves any of the three to the application is an [engine](/docs/add-framework/implementation-rules/engine/), however many applications are written against it, and so is a low-level server library. A runtime's built-in server (`node:http`, `Deno.serve`, `Bun.serve`, Go's `net/http`) is an engine whatever routing it offers.

The entry uses the framework that way: its handlers get the request parsed by the framework and give back a status, headers and body for the framework to frame.

How fully the framework does that work is graded rather than gated. Routing with path parameters, a middleware pipeline, a request handed over whole - parameters, headers, a body buffered or streamed - and a response declared rather than assembled are the four [completeness](/docs/scoring/completeness/) axes, and each one the framework leaves to you takes 2.5% off its composite.

## TLS and QUIC

TLS comes from an established TLS library, over TCP and over QUIC alike: the library does the handshake, and a framework with a handshake or a record layer of its own is an engine.

- An established library is one used well beyond the framework: OpenSSL, BoringSSL, rustls, SChannel, JSSE, Go's crypto/tls and the like.
- Over TCP the records are protected by the library or by the kernel (kTLS). Handing the kernel record keys derived from the library's traffic secret is fine.
- Over QUIC the packets are the QUIC implementation's - the framework's own or one it builds on - and the handshake they carry is still the library's, through the interface it has for QUIC: OpenSSL 3.5's `SSL_set_quic_tls_cbs`, BoringSSL's `SSL_set_quic_method`, Go's `tls.QUICConn`.

A record layer of the server's own is TLS of its own even when it calls the library's ciphers. It makes no difference where the code sits: in the entry, in the framework, or in a library the framework's authors ship.

## JSON

JSON is read and written by a published JSON library: JSON written for the entry - code in its own directory - makes the entry an engine. [Standard](standard/#use-standard-libraries-and-drivers) says which libraries count.

## The framework as published

The framework is a published one, used as it is published: no fork made for the entry, and nothing in it shaped to the benchmark. A path written for the benchmark's requests - keyed on its routes, headers or payloads - is the same whether it sits in the entry or in the framework.

## Coverage

A framework entry subscribes to every scored profile of each family it enters, and has a result on each: a profile it subscribes to but serves nothing on is not covered. An entry that runs one HTTP/1.1 profile runs every profile the HTTP/1.1 composite counts for frameworks, and the same holds for HTTP/2, HTTP/3, the database profiles, gRPC, WebSocket and the gateways. The entry is every directory that shares its `display_name`, and [Composite Score](/docs/scoring/composite-score/) lists which profiles count; a new profile, at weight 0 in its first week, joins them when it starts to count. A new entry that cannot is an engine. Entries already on the board that cover less are accepted as they are for now.

## Tiers

The tier grades **how proven the entry is in production**, on evidence the pull request gives: emerging and flagship need public evidence of production use by people beyond the framework's authors, and a new entry whose pull request gives none is experimental. Pick your best fit with `meta.json.type`; it may be adjusted on review.

- **Flagship** - a reference framework of its language or technology: real applications are built on it and run in production by people beyond its authors, and it is actively maintained.
- **Emerging** - a released, documented framework with some production use beyond its authors, short of being a reference.
- **Experimental** - new or unproven work: no production use to point to yet, or an established framework running on a server - its `engine` in `meta.json` - that is itself experimental. Ranked alongside frameworks, but hidden by default on the leaderboard (opt-in via the type filter).

All three are scored in the same framework normalization pool and can be combined on the leaderboard.

## Completeness

Framework entries also declare **`completeness`** in `meta.json`: which of routing, middleware, the request it hands you and the response it builds the server does for you. Each one it leaves to you costs 2.5% of the whole composite, so a framework that does all four keeps its full score and one that does none keeps 90% of it. A framework that routes without path parameters, or hands over a body only in raw chunks, is still a framework entry; it competes carrying the cost of what it leaves to you.

What counts as done on each axis, how to declare it, and how the multiplier is computed are on the [Completeness](/docs/scoring/completeness/) page. Engine and infrastructure entries are not graded on it.

## Mode

Every framework entry - flagship, emerging or experimental - also declares a **mode** in `meta.json.mode`: standard, or tuned, which is the same implementation with the framework configured and built beyond what Standard allows. The same framework can be submitted in either mode; tuned entries are marked with a ring on the leaderboard and ranked alongside standard ones. An entry is standard only when every Standard rule holds for it, and tuned when only the rules Tuned relaxes do not. A framework's standard and tuned entries are separate entries of the same tier, and a framework is not split into entries per profile.

{{< cards >}}
  {{< card link="standard" title="Standard" subtitle="Default, production-style usage: documented framework APIs, production settings, and standard libraries." icon="shield-check" >}}
  {{< card link="tuned" title="Tuned" subtitle="The same implementation as Standard, with the framework configured and built beyond production defaults." icon="adjustments" >}}
{{< /cards >}}
