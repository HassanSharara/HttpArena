ARG RUST_VERSION=1.98-trixie
ARG CAPH_REF=6023e303c487adb13f3594105fdb481746923171

FROM rust:${RUST_VERSION} AS build
ARG CAPH_REF

RUN apt-get update && apt-get install -y --no-install-recommends \
      brotli ca-certificates cmake curl git gzip nghttp2-client openssl util-linux && \
    rm -rf /var/lib/apt/lists/* && \
    rustup component add llvm-tools

WORKDIR /src
COPY module /module
COPY pgo-train.sh /tmp/pgo-train.sh

RUN git init && \
    git remote add origin https://github.com/Nexaaly/Caph.git && \
    git fetch --depth 1 origin "${CAPH_REF}" && \
    git checkout --detach FETCH_HEAD && \
    HOST_TRIPLE="$(rustc -vV | sed -n 's/^host: //p')" && \
    LLVM_PROFDATA="$(rustc --print sysroot)/lib/rustlib/${HOST_TRIPLE}/bin/llvm-profdata" && \
    rustc -V && curl --version | head -n 2 && h2load --version && brotli --version && \
    cargo fetch --locked --manifest-path /src/Cargo.toml && \
    cp /src/Cargo.lock /module/Cargo.lock && \
    cargo test --offline --manifest-path /module/Cargo.toml && \
    CFLAGS="-O3 -march=native" \
    RUSTFLAGS="-C target-cpu=native -C profile-generate=/tmp/pgo-data" \
      cargo build --release --locked --offline --manifest-path /module/Cargo.toml --target "${HOST_TRIPLE}" --bin caph-httparena && \
    sh /tmp/pgo-train.sh "/module/target/${HOST_TRIPLE}/release/caph-httparena" /tmp/pgo-data && \
    "$LLVM_PROFDATA" merge -o /tmp/pgo.profdata /tmp/pgo-data/caph-pgo-*.profraw && \
    "$LLVM_PROFDATA" show --topn=25 /tmp/pgo.profdata && \
    CFLAGS="-O3 -march=native" \
    RUSTFLAGS="-C target-cpu=native -C profile-use=/tmp/pgo.profdata" \
      cargo build --release --locked --offline --manifest-path /module/Cargo.toml --target "${HOST_TRIPLE}" --bin caph-httparena && \
    cp "/module/target/${HOST_TRIPLE}/release/caph-httparena" /src/caph && \
    strip /src/caph && \
    rm -rf /tmp/pgo-data /tmp/pgo.profdata /tmp/pgo-train.sh

FROM debian:trixie-slim

COPY --from=build /src/caph /usr/local/bin/caph
COPY Caphfile /etc/caph/Caphfile
COPY Caphfile.tls /etc/caph/Caphfile.tls
COPY start.sh /usr/local/bin/start.sh
RUN chmod 0755 /usr/local/bin/start.sh

EXPOSE 8080 8081 8443/tcp 8443/udp 9000

CMD ["/usr/local/bin/start.sh"]
