FROM debian:12-slim AS compiler
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl gcc git libc6-dev \
    && rm -rf /var/lib/apt/lists/*
ENV FAI_HOME=/opt/fai PATH=/opt/fai/bin:$PATH
RUN curl -fsSL --retry 3 https://github.com/Krzysztof-Cieslak/fai/releases/download/v0.3.3/install.sh -o /tmp/install.sh \
    && echo '2d6be0fc8c66df8a68841e0598cbf33b5917b8b63b20dd401df9d20688331026  /tmp/install.sh' | sha256sum -c - \
    && sh /tmp/install.sh --version 0.3.3 --no-modify-path

FROM compiler AS build
WORKDIR /app
COPY fai.toml fai.lock ./
COPY src ./src
RUN fai build --locked --release --no-daemon --out /server

FROM debian:12-slim
COPY --from=build /server /server
USER 65534:65534
EXPOSE 8080 8081
ENTRYPOINT ["/server"]
