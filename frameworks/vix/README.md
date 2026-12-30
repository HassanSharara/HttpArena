# vix on HttpArena

vix entry for HttpArena: HTTP/1.1 and WebSocket served by `vix.viper`, built in
`tuned` mode.

## Notes

- `json-comp` writes the dataset answer directly into the reusable response buffer and
  uses the built-in `vix.middleware.gzip`; `json` uses `vix.jsondoc`, the framework's
  standard dynamic JSON document module.
- `json-tls` and `8gbit` are served over HTTP/1.1 + TLS on `:8081` when
  `/certs/server.crt` and `/certs/server.key` are present (`TLS_CERT` and `TLS_KEY`
  override the paths). `8gbit` echoes `POST /echo` byte for byte.
- `async` answers `GET /delay/{ms}` by detaching the connection to its hub loop and
  arming a timer, so waiting requests hold no worker thread.
- With `WORKERS` unset, vix resolves the worker count from the process affinity mask,
  so the arena's 64-CPU cpuset gets 64 workers instead of the host's 128 logical CPUs.
- `max_concurrent` is removed: for `viper` the worker pool bounds concurrency, while
  `adapter/fast` and in-process `serve` have no core limit; graceful shutdown joins the
  tasks that own the connections.
- The image is built with `-prod -d vix_openssl` and links the runtime `libssl3` package;
  the framework default build still uses its bundled mbedTLS.
- The app reads `ADDR`, `DATASET`, `WORKERS`, `TLS_CERT` and `TLS_KEY` from the environment.
