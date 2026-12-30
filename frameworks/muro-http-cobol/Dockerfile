# GnuCOBOL 3.2 from Debian trixie. The compiler stays in the build stage.
FROM debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends gnucobol3=3.2-3 python3 \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY core/htcpcp.cob core/htcpcp.cob
COPY host/server.cob host/server.cob
COPY scripts/pgo_train.py scripts/pgo_train.py
# -D LINUX selects Linux socket and epoll constants; -D ARM64 selects the
# 16-byte aarch64 struct epoll_event layout and arm64 syscall numbers.
# -fstatic-call turns CALL "socket" into a direct libc call.
# Linux uses SOCK_NONBLOCK and accept4 directly, so no C shim is compiled.
# Two-stage compiler PGO trains on varied RFC 2324 HTCPCP traffic via
# scripts/pgo_train.py (varied Host values, header orders, extra headers,
# URI authorities, pot numbers, weights, and error cases).
RUN ARCH_FLAG=""; \
    CC_FLAGS=""; \
    case "$(uname -m)" in \
        aarch64|arm64) ARCH_FLAG="-D ARM64" ;; \
        x86_64|amd64) CC_FLAGS="-march=x86-64-v2 -mtune=znver2 -fno-plt" ;; \
    esac; \
    mkdir -p build/pgo \
 && cobc -x -free -O3 -fstatic-call -D LINUX $ARCH_FLAG \
    --save-temps=build/pgo \
    -A "${CC_FLAGS:+$CC_FLAGS }-fprofile-generate=/src/build/pgo" \
    -Q "-fprofile-generate=/src/build/pgo" \
    -o build/pgo/server-gen host/server.cob core/htcpcp.cob \
 && python3 scripts/pgo_train.py /src/build/pgo/server-gen \
 && cobc -x -free -O3 -fstatic-call -D LINUX $ARCH_FLAG \
    --save-temps=build/pgo \
    -A "${CC_FLAGS:+$CC_FLAGS }-flto -fprofile-use=/src/build/pgo -fprofile-correction" \
    -Q "-flto -fprofile-use=/src/build/pgo" \
    -o server host/server.cob core/htcpcp.cob \
 && rm -rf build/pgo

FROM debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
RUN apt-get update \
 && apt-get install -y --no-install-recommends libcob4t64=3.2-3 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/server /server
EXPOSE 8080
CMD ["/server"]
