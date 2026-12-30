# SimpleW

SimpleW is Modern Web Server for .NET. Designed for Simplicity. Built for Speed.

## Stack

- **Language:** C# / .NET 11
- **Framework:** SimpleW
- **Engine:** SimpleW
- **Build:** Framework-dependent publish, `runtime:11.0`

## Endpoints

| Endpoint | Method | Description |
|----------|--------|-------------|
| `/pipeline` | GET | Returns `ok` (plain text) |
| `/baseline11` | GET | Sums query parameter values |
| `/baseline11` | POST | Sums query parameters + request body |
| `/baseline2` | GET | Sums query parameter values (HTTP/2 variant) |
| `/json/{count}?m=N` | GET | Processes the first `count` dataset items and computes `total = price * quantity * N` |
| `/async-db?min=X&max=Y&limit=N` | GET | Postgres range query with JSON response |
| `/crud/items` | GET/POST | Paginated list and create endpoint for the CRUD profile |
| `/crud/items/{id}` | GET/PUT | Cached read and cache-invalidating update endpoint |
| `/echo` | POST | Returns the request body back verbatim |
| `/spec`, `/spec/headers` | GET, HEAD, OPTIONS, POST | The compliance route ([contract](https://http-arena.com/docs/test-profiles/compliance/)) for the h1 and h2 suites |
| `/static/{filename}` | GET | Serves preloaded static files with MIME types |
| `/ws` | WS | Echo websocket endpoint |

## Notes

- Plain HTTP listens on `8080`.
- If `/certs/server.crt` and `/certs/server.key` are mounted, HTTPS for `json-tls` listens on `8081`.

## Compliance and resilience

`meta.json` enables HTTP/1.1 and WebSocket compliance (`spec: ["h1", "ws"]`)
and opts into resilience (`resilience: true`). From the repository root:

```bash
./scripts/spec.sh simplew --save
./scripts/resilience.sh simplew --save
```

Resilience runs separately on a dedicated Linux benchmark host; it is not run by `/benchmark`.
