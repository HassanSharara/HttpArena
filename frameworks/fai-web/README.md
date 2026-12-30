# Fai Web

[Web 0.2.2](https://github.com/Krzysztof-Cieslak/fai/tree/packages/web/v0.2.2/packages/web)
is a functional web framework for [Fai 0.3.3](https://github.com/Krzysztof-Cieslak/fai/releases/tag/v0.3.3).
The Docker build compiles [the application](src/Main.fai) ahead of time with
`fai build --locked --release`. The runtime image contains one native executable.
It uses the default worker count, socket settings, and HTTP and TLS configuration.

One `Router` handles HTTP/1.1 on port 8080 and HTTPS on 8081. `Web.serve` and
`Web.serveTls` bind all IPv4 interfaces. TLS uses rustls with the certificate and
key mounted at `/certs/server.crt` and `/certs/server.key`.

| Route | Handler |
| --- | --- |
| `GET` and `POST /baseline11?a=…&b=…` | Read the query parameters with `Web.query`, add the integer POST body when present, and return the sum with `Web.text`. |
| `GET /delay/{ms}` | Read the duration with `Web.intParam` and pass it unchanged to `Http.delayedBody`. Return the decimal duration as plain text after the delay. |
| `POST /json?k=…` | `Web.bindJsonUsing` reads a dynamic `JsonDocument`. Reverse and rotate every array, then write the complete result with `Web.jsonUsing JsonDocument.toBytes`. |
| `GET /json/{count}?m=…` | Select the first `count` items, compute `price × quantity × m` per item, and return the full document with `Web.jsonUsing JsonDocument.encode`. `Web.gzip` negotiates compression per request at the default level. |
| `POST /echo` | Return the received bytes through `Web.byteStream`, using the server's normal HTTP framing. |

The delay handler builds a [delayed response](https://github.com/Krzysztof-Cieslak/fai/blob/v0.3.3/samples/HttpDelayedBody.fai)
for each request and returns it with `Web.Halt`. The HTTP server waits for
that request's timer before sending the response and handles framing and
connection reuse. On eligible Linux connections it can release the handler
stack during the wait.

Fai's standard [JsonDocument](https://github.com/Krzysztof-Cieslak/fai/blob/v0.3.3/std/primitives/JsonDocument.fai)
parser owns decoded keys and strings. Each POST parses a new document,
checks for duplicate names and permutes its arrays at every depth.
Web handles media types, request bodies, errors and response headers.

At startup the application reads `/data/dataset.json`, copies each product's
decoded fields and extracts prices and quantities as integers. On every GET
it builds a fresh column of totals. `JsonDocument.rows` combines the two
columns, and the standard serializer writes every field of every selected
item. The application keeps no serialized items or compressed responses.
The [JSON package](https://github.com/Krzysztof-Cieslak/fai/tree/packages/json/v0.1.2/packages/json)
provides checked integer conversion and diagnostic messages. `fai.lock`
pins all four packages for Linux x86-64 and ARM64.

From the HttpArena repository root on Linux with Docker:

```sh
./scripts/validate.sh fai-web
./scripts/benchmark-lite.sh fai-web baseline
```
