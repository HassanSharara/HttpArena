---
title: Implementation Guidelines
seo_title: "Fortunes Template Rendering Benchmark: Implementation Guide"
description: "Endpoint contract, request and response shapes, and the anti-cheat constraints a framework must satisfy for the Fortunes template rendering benchmark."
---
{{< type-rules standard="Must render the response with a template engine - the framework's own, or else a published engine for the language - with a documented templating syntax, variable interpolation, control flow (loop/if), and HTML auto-escaping by default. Examples: Razor / Razor Pages / Razor Components, Jinja2, ERB, Twig, Blade, html/template, Thymeleaf, Freemarker, Handlebars, Pug, Liquid, Tera, Askama, Maud, templ. Only where no published engine works with the framework may the entry write its own, and it has to meet the same bar. The template is a separate artifact (file, embedded resource, or compile-time component), not strings put together in the handler, and it loops over the rows and escapes each message itself: no HTML built in code and passed in raw. Every request runs the query, appends the runtime row, sorts and renders: no cached rows, fragments or pages. The entry only reads the database." tuned="The implementation is Standard's: the template engine renders the page from the rows on every request, with no cached rows, fragments or pages, and the database only read. May tune the engine's configuration - template caching or precompilation it offers - the driver's pools and options, and the framework's settings." engine="The rendering is free. Every request still runs the query, appends the runtime row, sorts and HTML-escapes user content, with no cached rows, rendered fragments or pages, and the entry only reads the database." >}}

The Fortunes profile measures template-engine throughput on a realistic page-rendering pipeline: query 200 rows from Postgres, append a runtime row in memory, sort, and render an HTML page via the framework's chosen template engine.

**Diverges from TechEmpower Fortunes (12-row spec) by design.** With only 12 rows the per-request render time is dwarfed by the PG round-trip, so the profile ends up measuring the database driver more than the template engine. Bumping the seed to 200 rows scales render cost linearly while leaving query cost effectively constant (still one round-trip, still single-page table read), shifting the bottleneck from PG-throughput to framework-CPU - which is what the profile name actually claims to measure.

**Scored on the Database board**, next to Async Database. The render path counts here - the query, the template engine and the escape-aware HTML (Razor vs Jinja2 vs ERB vs Askama, etc.). A framework entry that runs Async Database runs Fortunes too: both count on the Database board.

**Connections:** 1,024

**CPUs:** 32 for the server, 32 for the load generator and the rest for Postgres - see the [CPU layout](../../database/#cpu-layout).

## How it works

1. A Postgres container runs alongside the framework container on the same host, listening on `localhost:5432`. The same connection pool used by `async-db` is shared.
2. On each `GET /fortunes` request the framework:
   - Reads all 200 rows from the `fortune` table (`id`, `message`).
   - Appends a runtime row in memory: `{ id: 0, message: "Additional fortune added at request time." }` - total 201 rows.
   - Sorts the combined list by `message` using ASCII / ordinal byte order (not locale-aware).
   - Renders an HTML page containing a `<table>` with one `<tr>` per fortune.
3. Returns `Content-Type: text/html` (with optional `; charset=utf-8`).

The runtime-injected row is the load-bearing design decision - it forces the rendered HTML to differ structurally from the raw DB result, which makes "cache the whole page once and serve bytes" optimizations invalid.

## What it measures

- **Template engine throughput** - interpolation, loop expansion, layout/partial composition.
- **HTML escape correctness** - row 11 contains a raw `<script>` tag in the database; the engine must emit it as `&lt;script&gt;` in the rendered output. Auto-escape is the safe default in every modern engine; this profile pins that down as a contractual requirement.
- **End-to-end pipeline cost** - Postgres read + sort + render + response write, all on one event-loop tick.

## Database schema

The `fortune` table in Postgres (200 rows seeded; same Postgres instance as `async-db`):

```sql
CREATE TABLE fortune (
    id      INTEGER PRIMARY KEY,
    message TEXT NOT NULL
);
```

Rows 1–12 match the TechEmpower Fortunes seed (including the `<script>` row at id 11, which is the load-bearing escape check). Rows 13–200 are synthetic adages generated to give the renderer per-row work - each contains `&`, `'`, `"`, and an em-dash so the engine's escape codepath runs on every cell, not just on row 11. See `data/pgdb-seed.sql` for the exact rows.

## SQL query

```sql
SELECT id, message FROM fortune
```

No `ORDER BY` - the framework sorts in-memory after appending the runtime row.

## Runtime row injection

After the DB query and before sorting, append:

```
{ id: 0, message: "Additional fortune added at request time." }
```

The id `0` and the literal text are fixed across all frameworks for validation parity.

## Sort

Sort the combined 201-row list by `message` using ordinal / byte / ASCII comparison. With the seed data this puts the `<script>...` row first (`<` is 0x3C, lower than any letter) and the multi-byte UTF-8 rows last.

Locale-aware comparison is **not** allowed because it produces different orderings on different runtimes - use the ordinal/byte equivalent of your language's `String.CompareOrdinal` / `bytes.Compare` / `strcmp`.

## Expected response

```
GET /fortunes HTTP/1.1
```

A complete HTML document with:
- `Content-Type: text/html` (charset optional but recommended)
- `<!DOCTYPE html>` declaration
- A `<table>` with one header row (`<tr><th>id</th><th>message</th></tr>`) and 201 data rows.
- All `message` values HTML-escaped - row 11 must render as `&lt;script&gt;...&lt;/script&gt;`, never as a raw `<script>` tag.

Total body size lands between roughly 18–40 KB depending on engine formatting.

Validation does not enforce byte-for-byte equality - it checks features (Content-Type, DOCTYPE, row count, runtime-row text, escape correctness, body size band). See [Validation](validation/) for exact checks.

## Standard vs Tuned

**Standard** entries should look like idiomatic templated HTML in the framework - a `.cshtml` Razor page, a Jinja2 template loaded via `flask.render_template`, an ERB view in Sinatra, a `templ` component in Go, etc. The template lives in its own file and is composed (or compiled) by the engine. Auto-escaping is on; user content goes through `@variable` / `{{ variable }}` syntax that escapes by default. A framework without a template engine uses a published one for its language; an entry writes its own only where none works with the framework.

**Tuned** entries render the same template through the same engine. What they may tune is configuration: the template caching or precompilation the engine offers, the driver's pools and options, and the framework's settings.

HTML put together in code - `StringBuilder.Append`, `bytes.Buffer.WriteString`, `<<` concatenation, byte-slice writers - is for **Engine** entries, whose rendering is free. Their handler still:
- Queries the DB per request (no pre-rendered response cache).
- Appends the runtime row and sorts.
- HTML-escapes user content: `<`, `>`, `&`, `"` and `'` at minimum.

## Why it is ranked on the Database board

Template engine choice dominates the result far more than HTTP-stack quality. A framework using a compile-time engine like Razor source-gen, Askama, Maud, or `templ` will look 5–10× faster than the same framework using a runtime-parsed engine like Jinja2 or ERB. That gap is real and worth showing - but rolling it into the HTTP/1.1 composite would let template-engine choice swamp the comparisons of HTTP paths. So Fortunes counts on the Database board, beside Async Database, and not in the HTTP/1.1 composite.

## Why 200 rows instead of TE's 12

TechEmpower Fortunes uses 12 rows - at that size, the per-request render takes microseconds and the dominant cost is the PG round-trip + network protocol, not the template engine. Frameworks with the same template engine but different DB drivers end up ranked by DB driver, defeating the profile's purpose.

Bumping to 200 rows scales render cost linearly (more interpolation, more escape work, more bytes to write) while leaving query cost effectively flat (the table still lives in a single 8 KB shared-buffer page; one round-trip serializes 200 rows nearly as fast as 12). At 1024 connections the bottleneck shifts from PG-throughput to framework-CPU - i.e. the actual template engine. That's the trade: lose direct TE leaderboard comparability, gain a column that means what its name says.
