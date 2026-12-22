---
title: Implementation Rules
seo_title: "Implementation Rules by Entry Type"
description: "Every entry declares a type in meta.json. Learn which rules apply to framework, engine, infrastructure and experimental entries, and how each is ranked."
weight: 5
rules: all
---

Every entry declares a **type** in `meta.json` - what it is and how it is ranked. The split is about what the entry does: a framework entry does the application's HTTP work for it - routing, request parsing, response building - and an engine leaves that work to the application. The framework tiers then grade how production-proven a framework is. Framework entries (Flagship / Emerging / Experimental) additionally declare a **mode** (Standard or Tuned). The rules on [Every Entry](all-entries/) apply to all of them; each type and mode adds its own.

{{< cards >}}
  {{< card link="all-entries" title="Every Entry" subtitle="The rules that bind every entry, whatever its type and mode: pinned sources, the mounted inputs, responses computed per request." icon="shield-check" >}}
  {{< card link="frameworks" title="Frameworks" subtitle="Servers that route requests, parse them and build responses for the application, tiered by how production-proven they are. Run in Standard or Tuned mode." icon="collection" >}}
  {{< card link="engine" title="Engine" subtitle="HTTP implementations that leave the application's HTTP work to it (raw sockets, protocol hosts, runtime built-in servers). Ranked separately." icon="lightning-bolt" >}}
  {{< card link="infrastructure" title="Infrastructure" subtitle="Reverse proxies and static-file servers (nginx, Caddy, h2o) without an app framework layer." icon="server" >}}
{{< /cards >}}

## Which rules apply

An entry follows the rules for [every entry](all-entries/), then the rules of its type, and a framework entry those of its mode as well. Each profile it subscribes to adds the rule in its box for that type or mode; a tuned entry keeps the Standard rule as well, which its tuned rule only adds configuration to. Where a profile's box and a type or mode page say different things, the box applies on that profile; a setting a box allows, it allows for the whole entry, since one image serves every profile.

## Deciding the type

The type follows what the entry does, checked in this order: a published proxy or file server run from its own configuration is infrastructure; a server that leaves the application's HTTP work to it, runs TLS of its own, or whose server or JSON is written for the entry is an engine; and one that does that work on published libraries is a framework.

1. A published reverse proxy or static-file server, run from its own configuration, that answers the benchmark's endpoints only through modules loaded the way the server documents, is **infrastructure**. Endpoints written in a general scripting layer it embeds - Lua, PHP, mruby - make it something other than infrastructure, and rules 2 and 3 decide what.
2. It is an **engine** if any of these holds:
   - its handlers are written directly against a protocol interface: WSGI, ASGI, Rack, Ring, FastCGI
   - it is a runtime's built-in server, whatever routing it offers, or a server that leaves routing, request parsing or response building to the application
   - its server or its JSON is written for the entry: code in the entry's directory rather than a published framework or library
   - its TLS is its own: a handshake or a record layer, over TCP or QUIC, that is not an [established TLS library's](frameworks/#tls-and-quic), in the entry or in the framework
3. A server that routes requests, parses them and builds responses for the application, with JSON and TLS from published libraries, is a **framework** entry; a new one also runs every scored profile of each family it enters. Its tier then grades how proven it is in production.

