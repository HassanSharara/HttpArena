# barejs-grpc

Zero-dependency gRPC server using [`barejs/grpc`](https://github.com/xarhang/bareJS) on Bun 1.5 with BareJS's built-in HTTP/2 transport and Proto3 codec.

- **Service:** `benchmark.BenchmarkService/GetSum` (`SumRequest{ int32 a = 1; int32 b = 2; }` -> `SumReply{ int32 result = 1; }`)
- **h2c:** port `8080`
- **h2+TLS (ALPN `h2`):** port `8443` when `/certs/server.crt` and `/certs/server.key` are mounted
- **Concurrency:** cgroup-aware multi-worker processes sharing both ports with `SO_REUSEPORT` (`reusePort: true`)
