FROM rust:1.99-bookworm AS build
# ISA-L is C and assembly; Python and OpenSSL are for build-time PGO training.
RUN apt-get update && apt-get install -y --no-install-recommends nasm autoconf automake libtool python3 openssl && rm -rf /var/lib/apt/lists/*
RUN rustup component add llvm-tools-preview
WORKDIR /app
ENV RUSTFLAGS="-C target-cpu=native"
COPY Cargo.toml Cargo.lock ./
COPY src ./src
COPY train-pgo.py ./
# The training server starts a worker per CPU for each of its two apps, and every worker needs
# file handles of its own: on a big machine that's more than a build's default limit of open
# files. So the limit goes up to the build's hard limit, and the training runs on 16 CPUs.
RUN mkdir -p /tmp/cpeak-pgo && \
    RUSTFLAGS="$RUSTFLAGS -C profile-generate=/tmp/cpeak-pgo" \
      CARGO_TARGET_DIR=/tmp/cpeak-pgo-build cargo build --release --locked && \
    ulimit -n "$(ulimit -Hn)" && \
    LLVM_PROFILE_FILE=/tmp/cpeak-pgo/cpeak-%m-%p.profraw \
      taskset -c 0-15 python3 train-pgo.py /tmp/cpeak-pgo-build/release/httparena-cpeak && \
    "$(rustc --print target-libdir)/../bin/llvm-profdata" merge -o /tmp/cpeak.profdata /tmp/cpeak-pgo/*.profraw && \
    RUSTFLAGS="$RUSTFLAGS -C profile-use=/tmp/cpeak.profdata" cargo build --release --locked

FROM debian:bookworm-slim
COPY --from=build /app/target/release/httparena-cpeak /server
CMD ["/server"]
