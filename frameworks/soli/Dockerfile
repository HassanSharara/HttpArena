FROM debian:trixie-slim AS soli
ARG SOLI_VERSION=3.11.0
ARG SOLI_SHA256=26b0a9d290fa8dd7d056762d5115ab5f5146b42fd2b036667c9ff9a0402ff861
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl && rm -rf /var/lib/apt/lists/*
RUN curl -fsSLo /tmp/soli.tar.gz "https://github.com/solisoft/soli_lang/releases/download/v${SOLI_VERSION}/soli-linux-amd64.tar.gz" \
    && echo "${SOLI_SHA256}  /tmp/soli.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/soli.tar.gz -C /usr/local/bin soli

FROM debian:trixie-slim
COPY --from=soli /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=soli /usr/local/bin/soli /usr/local/bin/soli
WORKDIR /app
COPY soli.toml start.sh ./
COPY config config
COPY app app
ENV APP_ENV=production \
    SOLI_APP_HOSTS=localhost \
    SOLI_COMPRESS=gzip \
    SOLI_COMPRESS_CACHE_MB=0 \
    SOLI_WS_WORKERS=0 \
    SOLI_WORKER_CONCURRENCY=256 \
    SOLI_MAX_CONNECTIONS=0 \
    SOLI_BODY_BUDGET_PER_IP_BYTES=0 \
    SOLI_WS_MAX_CONNECTIONS=0 \
    SOLI_WS_MAX_CONNECTIONS_PER_IP=0 \
    SOLI_WS_MAX_MESSAGES_PER_SEC=0
EXPOSE 8080 8081
CMD ["/app/start.sh"]
