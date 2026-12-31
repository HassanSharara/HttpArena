#FROM rust:1.97-bookworm AS build
#WORKDIR /app
## Build on the benchmark host, or a CPU with compatible instruction sets.
#ENV RUSTFLAGS="-C target-cpu=native"
#COPY Cargo.toml Cargo.lock ./
#RUN mkdir src && echo "fn main() {}" > src/main.rs && cargo build --release --locked \
#    && cargo clean --release -p water_http_arena && rm src/main.rs
#COPY src ./src
#COPY templates ./templates
#RUN cargo build --release --locked
#
#FROM debian:bookworm-slim
#COPY --from=build /app/target/release/water_http_arena /server
#EXPOSE 8080 8081
#CMD ["/server"]


FROM rust:1.94-trixie AS build
WORKDIR /app
# Build on the benchmark host, or a CPU with compatible instruction sets.
ENV RUSTFLAGS="-C target-cpu=native"
COPY Cargo.toml ./
RUN mkdir -p src templates && echo "fn main() {}" > src/main.rs \
    && cargo build --release \
    && cargo clean --release -p water_http_arena \
    && rm -rf src
COPY src ./src
COPY templates ./templates
RUN cargo build --release

FROM debian:trixie-slim
COPY --from=build /app/target/release/water_http_arena /server
EXPOSE 8080 8081
CMD ["/server"]