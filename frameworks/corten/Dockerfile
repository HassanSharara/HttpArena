FROM rust:1-trixie AS build
RUN apt-get update && apt-get install -y --no-install-recommends pkg-config libzstd-dev python3 python3-brotli openssl && rm -rf /var/lib/apt/lists/*
ENV ZSTD_SYS_USE_PKG_CONFIG=1
WORKDIR /src
RUN rustup component add llvm-tools
COPY Cargo.toml Cargo.lock ./
# Install the CLI from the same Corten release as the app.
RUN cli_version='=0.6.0'; \
    framework_version=$(python3 -c 'import tomllib; print(tomllib.load(open("Cargo.toml", "rb"))["dependencies"]["corten"]["version"])') && \
    (test "$cli_version" = "$framework_version" || { printf 'Corten CLI %s does not match framework %s\n' "$cli_version" "$framework_version" >&2; exit 1; }) && \
    cargo install --locked --root /usr/local --version "$cli_version" corten-cli
COPY src ./src
# Keep fetched sources in the build stage so a replayed layer can still train offline.
RUN cargo fetch --locked
COPY train.py ./
RUN --network=none \
    mkdir /certs /data && \
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=127.0.0.1 \
        -addext subjectAltName=IP:127.0.0.1 -keyout /certs/server.key -out /certs/server.crt && \
    python3 train.py --fixture && \
    CARGO_NET_OFFLINE=true corten build --locked --profile-from python3 train.py && \
    cp target/release/httparena-corten /server

# Use the same allocator settings as the Dockerfile `corten new` writes.
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends libzstd1 libjemalloc2 && rm -rf /var/lib/apt/lists/*
ENV LD_PRELOAD=libjemalloc.so.2
ENV MALLOC_CONF=background_thread:true,tcache_max:524288
COPY --from=build /server /server
ENV HOST=0.0.0.0
CMD ["/server"]
