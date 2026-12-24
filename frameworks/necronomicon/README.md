# Necronomicon

[Necronomicon](https://github.com/MDA2AV/Necronomicon) is an HTTP/1.1 server framework
in COBOL (GnuCOBOL 3.2): a worker process per CPU, each with its own `SO_REUSEPORT`
listener and epoll loop; a one-pass HTTP/1.1 parser; routes whose `{path}` and
`?query` parameters are bound before the handler runs; handlers that answer later;
gzip middleware; TLS through OpenSSL. Every system call is CALLed from COBOL.

This entry is the application only. `app.cob` registers the routes and has one
handler per endpoint; the Dockerfile builds the framework from its repository at a
pinned commit.

| Endpoint | Handler |
|---|---|
| `GET`, `POST /baseline11?a&b` | the sum of `a`, `b` and the body's number |
| `GET /delay/{ms}` | `nec-sleep` for `ms`, then `ms` |
| `POST /echo` (TLS on 8081) | the body as it came |
| `GET /json/{count}?m` | the dataset's first `count` items with their totals, written from COBOL records by the framework's record writer |
| `POST /json?k` | the body parsed into a JSON document, every array reversed and turned right by `k`, written back |

`/data/dataset.json` is parsed once, before the workers start, with the framework's
JSON parser, and copied into COBOL records (`dataset.cpy`): an item's id, name,
category, price, quantity, active flag, tags and rating, and a total. Their shape -
which field is which member, in the order the profile gives - is described then, with
the framework's `nec-shape` calls. A request sets the totals of the items it answers
with - price times quantity times `m` - and the framework's `nec-json-generate`
writes the response from the records: `{"items": [...], "count": n}`. Nothing is kept
serialized between requests; every byte of the body is written from the records'
values on the request it answers.

What a reviewer may want to know:

- Each text in the records carries the mark the parser gave its string (`P`: nothing
  in it to escape). The writer copies a marked text in one move instead of looking at
  each byte; the mark is the framework's (`NJ-STR-PLAIN`, `nec-shape-plain-text`),
  set when the string was parsed.
- GnuCOBOL computes every `COMPUTE` and `MULTIPLY` in GMP decimals; the totals are
  multiplied with libgcc's `__multi3` (the compiler's own 128-bit multiply) instead.
- `POST /json?k` uses the framework's document model: parsed into nodes, arrays
  reordered by moving slots, written back.

TLS on 8081 is opened when `/certs/server.crt` is mounted; over TLS 1.3 the kernel
encrypts what is sent (kTLS) when its `tls` module is there, and OpenSSL decrypts
what is read - the framework's default. gzip is ISA-L's level 2, the framework's
documented default, through its middleware.
