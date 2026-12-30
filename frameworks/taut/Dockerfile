FROM ubuntu:24.04 AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl ca-certificates clang lld llvm-18 libc6-dev z3 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
ARG TARGETARCH
ARG TAUT_VERSION=v0.8.0
RUN set -eux; \
    if [ "$TARGETARCH" = "arm64" ]; then \
      ARCH_TRIPLE="aarch64-unknown-linux-gnu"; \
    else \
      ARCH_TRIPLE="x86_64-unknown-linux-gnu"; \
    fi; \
    curl -fsSL "https://github.com/taut-lang/taut/releases/download/${TAUT_VERSION}/taut-${TAUT_VERSION}-${ARCH_TRIPLE}.tar.gz" -o /tmp/taut.tar.gz; \
    mkdir -p /opt/taut; \
    tar -xzf /tmp/taut.tar.gz --strip-components=1 -C /opt/taut; \
    rm /tmp/taut.tar.gz; \
    test -x /opt/taut/bin/taut; \
    test -d /opt/taut/share/taut/std
COPY main.taut /src/main.taut
ENV TAUT_STD_DIR=/opt/taut/share/taut/std
RUN set -eux; \
    /opt/taut/bin/taut build /src/main.taut --backend llvm --opt O3 -o /src/server; \
    strip /src/server || true; \
    ls -lh /src/server

FROM ubuntu:24.04
COPY --from=build /src/server /server
EXPOSE 8080
CMD ["/server"]
