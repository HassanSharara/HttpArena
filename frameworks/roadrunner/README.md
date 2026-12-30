# roadrunner

[Roadrunner](https://github.com/arizona-framework/roadrunner) is the pure-Erlang HTTP server from the Arizona framework. This entry runs it with HTTP/1.1, HTTP/2, WebSocket and gRPC, and packages a minimal OTP release wrapping roadrunner with the HttpArena endpoint contract.

## Profiles

Covered:

- `baseline`, `limited-conn`, `async`, `latency-1m`, `latency-10k`, `connections-1m`
- `json`, `json-comp`, `json-tls`, `8gbit`, `static-tls`
- `async-db`, `fortunes`
- `baseline-h2`, `static-h2`, `baseline-h2c`, `json-h2c`
- `unary-grpc`, `unary-grpc-tls`: roadrunner's gRPC, with messages from the module gpb generates from `proto/benchmark.proto`
- `echo-ws`, `echo-ws-pipeline`, `echo-ws-limited`

HTTP/3 is not part of this entry: roadrunner does the TLS handshake of its QUIC itself, and [a framework entry's has to come from a TLS library](https://http-arena.com/docs/add-framework/implementation-rules/frameworks/#tls-and-quic) ([#2077](https://github.com/http-arena/HttpArena/issues/2077)). It runs as an engine entry of its own, [roadrunner-h3](../roadrunner-h3).

`gateway-64`, `gateway-h3` and `production-stack` run this same server behind stock proxies, from the compose files in [`frameworks/roadrunner-gateway`](../roadrunner-gateway).

## JSON

Every JSON response goes through `roadrunner_resp:json/2` or `json/3`, roadrunner's default. Since v0.18.1 roadrunner's own code walks the term and encodes the keys of a list of like objects once for the whole list. Strings, keys and floats are written by `json` of Erlang/OTP, which also decodes the request bodies. For `json` it does so with `binary:copy/1` for every key and string, as the document has to hold its own.

## Settings

Apart from ports, protocols, certificates and the node's name and cookie, everything not listed here is at its default.

| Setting | Where | Why |
|---------|-------|-----|
| `max_clients => 1020000` | the listener on 8080 | `connections-1m` holds a million connections, the default cap is 16,384 |
| `socket_backlog => 32768` | the listener on 8080 | `async` opens 32,000 connections at once, and they wait in the listen backlog until they are accepted |
| `max_concurrent_requests => 16` | the `/parse` route only | the limit for one route from [roadrunner's guide to resource limits](https://github.com/arizona-framework/roadrunner/blob/main/docs/resource_limits.md): the costliest requests it takes at once must fit the resilience suite's 4 GiB |
| `roadrunner_compress` | the routes `/json/{count}`, `/public/json/{count}` and `/fortunes` | roadrunner's compression, a middleware that is off until a route names it. It has no settings |
| `+IOPt 13 +IOPp 100` | `config/vm.args` | one I/O poll thread for every eight schedulers, what the same guide recommends for machines with many cores. 13 is a percentage of the schedulers, so it follows the CPUs |
| `+C multi_time_warp` | `config/vm.args` | [the configuration the Erlang/OTP documentation prefers](https://www.erlang.org/doc/apps/erts/time_correction.html#multi-time-warp-mode) |
| Pool of `DATABASE_MAX_CONN` connections | `async-db`, `fortunes` and the gateway profiles | the size the runner sets, at most 256, and 32 where it sets none |
| `auto_reconnect => 2` | the same pool | opens a connection that the database dropped again after 2 seconds, an option from [ecpool's own example](https://github.com/emqx/ecpool#start-the-pool) |
| `az_nodiff` | the page of `fortunes` | leaves out the markers with which Arizona updates a page that is open in a browser. Nothing updates this one |

The h2c listener on 8082 had a `max_clients` and a `socket_backlog` of 8,192 before v0.18.1 and has the defaults now. They hold the 4,096 connections that `json-h2c` opens at once: roadrunner takes 16,384 clients, and since v0.17.0 a plain-TCP listener has a backlog of 1,024 for each of its ten acceptors, 10,240 in all, where v0.16.2 had 1,024 in all.

## Libraries

- **Postgres:** [epgsql](https://github.com/epgsql/epgsql) in a pool of [ecpool](https://github.com/emqx/ecpool). Each connection prepares every statement once, when it opens
- **`fortunes`:** the template engine of [Arizona](https://github.com/arizona-framework/arizona), the web framework that roadrunner belongs to
- **gRPC messages:** [gpb](https://github.com/tomas-abrahamsson/gpb), through `roadrunner_grpc_protobuf`

## Build

`docker build -t httparena-roadrunner frameworks/roadrunner` then run via `scripts/validate.sh roadrunner` from the repo root.
