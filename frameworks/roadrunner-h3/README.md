# roadrunner-h3

HTTP/3 from [Roadrunner](https://github.com/arizona-framework/roadrunner), the pure-Erlang HTTP server from the Arizona framework, with its own QUIC: `baseline-h3` and `static-h3`.

## Why it is an engine

Roadrunner does the TLS 1.3 handshake of its QUIC itself, with the ciphers of Erlang/OTP's `crypto`. [A framework entry's handshake has to come from a TLS library](https://http-arena.com/docs/add-framework/implementation-rules/frameworks/#tls-and-quic), and the one of Erlang/OTP has no interface for QUIC. So HTTP/3 runs here, and everything else in [the framework entry](../roadrunner).

## What is in this folder

Only the listener with HTTP/3, in `src/roadrunner_httparena_app.erl`. `build.sh` builds [the framework entry's folder](../roadrunner) with this module in place of its own. It is the same application with another listener, so the version, the handlers and the settings in `config/vm.args` are in this repository once and cannot drift apart.

Apart from its port, its protocols and its certificate, the listener is at its defaults.

## Build

`frameworks/roadrunner-h3/build.sh` then run via `scripts/validate.sh roadrunner-h3` from the repo root.
