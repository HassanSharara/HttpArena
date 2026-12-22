# cinatra

The benchmark service is maintained in cinatra at
[`benchmark/httparena/`](https://github.com/qicosmos/cinatra/tree/05eb41c042dd0ff7c147362e66f917aff436c107/benchmark/httparena).
This entry fetches that fixed revision and builds the cases there.
It explicitly enables `HTTPARENA_X86_64_V3` for the benchmark host. The local
cinatra Dockerfile instead builds the current checkout, with that option off
by default. The benchmark target always enables TLS and gzip, including when
cinatra's top-level SSL option is off. The benchmark TLS listener uses
cinatra's opt-in picotls TLS 1.3 transport (`HTTPARENA_PICOTLS_TLS=ON`, Fusion
AES-128-GCM with an EVP fallback); cinatra's default build keeps OpenSSL.

The entry requests `flagship` based on existing downstream use in
[yalantinglibs' coro_http](https://github.com/alibaba/yalantinglibs/blob/54f9c0642386e7860e8e11ada698c484dc562d7d/README.md#standalone-sublibraries)
and [Mooncake's HTTP metadata service](https://github.com/kvcache-ai/Mooncake/blob/504f2ae4a307abe095d3baa75d40ed2661b6481b/mooncake-store/src/http_metadata_server.cpp).
The benchmark configuration remains `tuned`.

## JSON

`POST /json?k=N` accepts a JSON object or array. Cinatra parses the complete
document with iguana, reverses every array at every depth, rotates each array
right by N modulo its length and returns the serialized document. Invalid
JSON receives HTTP 400.

HTTP listens on 8080. When the mounted certificate pair exists, HTTP/1.1 TLS
also listens on 8081. Worker counts follow the container affinity mask.
`CINATRA_THREADS`, `CINATRA_TLS_MULTI_BUFFER`, `DATASET_PATH`, `TLS_CERT` and
`TLS_KEY` are documented with the service.

```sh
./scripts/validate.sh cinatra
./scripts/benchmark.sh cinatra
```

Subscribed profiles include baseline, limited-conn, async, connections-1m,
latency-10k, latency-1m, json, json-comp, json-tls, static-tls, 8gbit and the
three WebSocket echo profiles.
