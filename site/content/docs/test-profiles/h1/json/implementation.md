---
title: Implementation Guidelines
seo_title: "JSON Round-Trip Benchmark: Implementation Guide"
description: "Endpoint contract, what a posted document may hold, the limits an entry must accept, and the run plan of the dynamic JSON round-trip benchmark."
---
{{< type-rules standard="Must read the body with the framework's own request binding or its standard JSON library into that library's document model (its dynamic JSON type: JsonNode, map[string]any, serde_json::Value and the like), reorder the arrays in that document, and write the response from it with the framework's standard JSON serializer. The document holds its own copy of every key and string: a zero-copy document, whose keys and strings are views of the request's bytes, is not one. Every request is parsed and serialized in full: no caches of bodies, parsed documents or responses, nothing spliced into the response from the request's text, and nothing that recognizes the benchmark's requests or the load generator." tuned="The implementation is Standard's. May tune the configuration of the framework and of its JSON library - never which library, nor a zero-copy document in place of the library's own." engine="May read and write JSON however it likes, but must answer any document within the contract below, every request in full: no kept answers, nothing spliced into the response from the request's text, and nothing that recognizes the benchmark's requests or the load generator." >}}

The client POSTs a JSON document over HTTP/1.1 on port 8080, and its structure is not known in advance: the benchmark's 4,096 requests have thousands of structures between them, and validation draws new ones on every run. The server parses the document into its dynamic JSON type, reorders every array in it by `k`, a number in the request's URL, and sends the document back. There is no class to bind it to: the test measures reading, changing and writing JSON whose structure only the data knows.

## How it works

1. The server listens on **port 8080**, serving HTTP/1.1
2. On each `POST /json?k=<k>` with `Content-Type: application/json`, the server:
   - parses the body, a JSON object or array, into a document model
   - reverses every array in it, at every depth, and then rotates it right by `k` places (`k` modulo the array's length)
   - serializes the document and responds `200` with `Content-Type: application/json`
3. A body that is not valid JSON gets a `4xx`

`k` is a whole number from 0 to 999,999,999. Objects keep their members as they are: their order is free. Nothing is read from disk: everything the server needs is in the request.

## Reordering the arrays

Reverse the array, then move its last `k mod n` elements to the front, where `n` is its length. An array of fewer than two elements stays as it is. With `k = 1`, `[a, b, c, d]` reversed is `[d, c, b, a]`, and rotated right by one, `[a, d, c, b]`; with `k = 2`, `[b, a, d, c]`.

Every array is reordered the same way, wherever it is: arrays inside objects, inside other arrays, and the root itself when it is an array. The order of operations within one array doesn't matter, as long as each array's own elements end up reordered once.

This is what makes the answer impossible to write without holding the document: a request can't be answered by copying its bytes, or by converting it a token at a time as it is read, because an array's first element in the answer is one read near its end. And because `k` changes with every request, an answer can't be kept for the next one.

## Request

```
POST /json?k=2 HTTP/1.1
Content-Type: application/json
Content-Length: 112

{"version":4,"tags":["a","b","c","d"],"orders":[{"uid":482913077,"lines":[1,2,3]},{"uid":731004512,"lines":[]}]}
```

## Response

```json
{"version":4,"tags":["b","a","d","c"],"orders":[{"uid":731004512,"lines":[]},{"uid":482913077,"lines":[2,1,3]}]}
```

Every array reordered, every value as it was sent: `4` stays an integer, the strings themselves, `true` and `null` themselves. The next body may have an array at its root or its records keyed by their ids, and none of these keys.

Key order and whitespace are free, a number may be written in any notation that reads back as the same number, and non-ASCII may come back as UTF-8 or as `\u` escapes. Nothing else may change.

## What a document may hold

Nothing about the structure is fixed: an entry must not assume any key, type or shape, and the same key can hold a number in one object and a string, an array or an object in the next. What every document keeps to:

| What | Rule |
|------|------|
| Root | an object or an array |
| Nesting | up to 32 levels of objects and arrays |
| Keys | any string: empty, non-ASCII, escaped, `"0"`, `"$ref"`, and keys that differ only in case (`Name` and `name` are two keys). No object repeats a key. |
| Integers | written without a fraction or an exponent, within ±(2^53 − 1), so JavaScript's numbers hold them exactly. Use 64-bit integers, not 32-bit ones. |
| Other numbers | always have a fraction, so they are never whole: `2.0` and `1e5` are never sent. They come back as the same double. |
| Strings | any length and content, `\u0000` included, sent as UTF-8 or as `\u` escapes, sent back as the same strings |
| `true`, `false`, `null` | come back as they were: `true` is not `1`, and a `null` is not left out |
| `{}` and `[]` | come back as they were: an empty object stays an object |
| Body | up to 1 MiB |

An integer comes back as an integer and a fraction as a fraction: `2` written back as `2.0` fails. Because no whole number is ever sent with a fraction or an exponent, a parser that reads every number as a double (JavaScript, Go's `any`) writes each one back as the kind it came as.

Some defaults stop short of this. Raise them or go around them:

- Express's `express.json()` takes 100 KB and Spring WebFlux 256 KB: raise the limit to 1 MiB.
- ASP.NET Core's minimal API binding of a `JsonNode` parameter builds its objects with the web defaults, whose keys are case-insensitive: an object holding both `Name` and `name` fails. Read the body with `JsonNode.Parse` instead. A `JsonElement` is read-only, so the arrays can't be reordered in it.
- System.Text.Json stops at 64 levels and Ruby's `JSON.parse` at 100: both above 32, but a lower limit of your own fails.
- Lua's `cjson` writes an empty array as `{}`, and numbers with 14 significant digits, unless told otherwise (`decode_array_with_array_mt(true)`, `encode_number_precision(16)`). PHP's `json_decode($body, true)` turns `{}` and `{"0": …, "1": …}` into arrays: use object mode.
- A serializer set to leave out nulls or default values drops fields.

## Parameters

| Parameter | Value |
|-----------|-------|
| Endpoint | `POST /json?k=<k>` on port 8080, HTTP/1.1 |
| Requests | 4,096, from 2 to 24 KiB, with thousands of structures between them: one to four record types in each, from keys no list holds |
| `k`, and every record's id | a random 9-digit number on every request, from a fixed seed: the same values, and the same work, on every run |
| Requests per connection | 25, then the connection closes and a new one moves on to the next request |
| Connections | 4096 |
| Warm-up | 1 round of 15 s, not measured |
| Runs | 3 of 15 s, the best kept |
| Checked under load | while each run goes, answers are checked as validation checks them; one wrong answer and the run does not count |
| Load generator | gcannon 0.15.0 or later |

The bodies wrap their records four ways, in turn: an array at the root, an object holding the list, the list one level further down, and an object keyed by the records' ids. A third of them carry their non-ASCII text as `\u` escapes.

`scripts/json_bodies.py` makes the requests, from a fixed seed with a generator of its own, so they are the same bytes on every machine. It writes them into `requests/json/` before the profile runs, and checks them against the fingerprint of the corpus the profile measures: a run never measures another corpus than this one. Changing the workload means changing the generator, writing the corpus again and recording its new fingerprint. Validation draws its documents from the same generator.

## Checked while the benchmark runs

Validation checks a server at rest. While each run goes, `scripts/json_checker.py` sends requests a server can't tell from gcannon's: the same templates, the same headers, the placeholders filled the same way, 25 to a connection. A few dozen a second, against hundreds of thousands. Every answer is compared, value by value, to the document its request carried, reordered by its `k`. A run counts only if at least 20 answers were checked and every one was right: a server that answers validation one way and the load another gets no result.

## Scoring

Scored for frameworks and engines, with **weight 0 for its first week**: the profile has its column, its ranking and its medals, but adds nothing to the composite yet. Its column header is marked **NEW**. See [weights](/docs/scoring/composite-score/#weights).
