# pot.cbl -> ferrobol (a COBOL compiler in Rust) -> Cranelift -> one native Linux binary
# The pinned commit is on ferrobol's main: cobolverse/ferrobol#26 (native speed), on top of
# #21-#25 (byte storage, C calls, the Linux native backend).
FROM rust:1-slim-trixie AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates \
 && rm -rf /var/lib/apt/lists/*
ARG FERROBOL_REV=1f80350b6a72d2691f44b81e070b338286b1f3c2
RUN git clone -q https://github.com/cobolverse/ferrobol /ferrobol \
 && git -C /ferrobol checkout -q $FERROBOL_REV \
 && RUSTUP_TOOLCHAIN=stable cargo build -q --release --manifest-path /ferrobol/Cargo.toml
WORKDIR /src
COPY pot.cbl .
# --native writes pot.exe (an ELF program on Linux, linked by cc)
RUN /ferrobol/target/release/ferrobol pot.cbl --native --no-run

FROM debian:trixie-slim
COPY --from=build /src/pot.exe /pot
EXPOSE 8080
CMD ["/pot"]
