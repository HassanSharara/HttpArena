# naati

[naati](https://github.com/malotho/naati) (`v0.1.14`), an NGINX-compatible server in Goose with a compiled-in HttpArena handler module (`harena.goose`) and native static file serving (`brotli_static` and `gzip_static`).

- **Stack:** Goose, AWS-LC `v5.18.0`, `zlib-ng 2.3.3`, `libdeflate v1.27`, Clang PGO + ThinLTO
- **Listeners:** `:8080` (H1/h2c/WS), `:8081` (H1 TLS), `:8082` (h2c), `:8443` (H2/H3), `:9000` (TLS live reload)
