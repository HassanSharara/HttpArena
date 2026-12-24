# vix on HttpArena

vix entry for HttpArena: HTTP/1.1 and WebSocket served by `vix.viper`, built in
`tuned` mode.

## Notes

- The Dockerfile pins V 0.5.3 at commit `9118ffb` (`v version`) and vix at the
  `v0.3.1` release commit `72a03e5`.
- `json-comp` uses `Response.json` (encoded into the reusable response buffer) and the
  built-in `vix.middleware.gzip`; `json` uses `vix.jsondoc`, the framework's standard
  dynamic JSON document module.
- `fortunes` renders the page directly into the reusable response buffer and escapes
  each message with `vix.html_escape`.
- The image is built with `-prod`.
- `BODY_BUFFER_MAX` caps the reusable response body buffer and defaults to 32768 bytes.
- The app reads `ADDR`, `DATASET`, `MAX_CONNS`, `WORKERS`, `READ_BUFFER`,
  `BODY_BUFFER_MAX`, `DATABASE_URL` and `DATABASE_MAX_CONN` from the environment.
