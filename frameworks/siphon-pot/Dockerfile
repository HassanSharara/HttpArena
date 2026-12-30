FROM debian:trixie-slim AS builder
RUN apt-get update && apt-get install -y --no-install-recommends gnucobol3 gcc libc6-dev \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY siphon.cob .
RUN test "$(dpkg-query -W -f='${Version}' gnucobol3)" = 3.2-3 \
    && cobc -x -free -O3 -o /siphon siphon.cob

FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends libcob4t64=3.2-3 libncursesw6=6.5+20250216-2 \
    && rm -rf /var/lib/apt/lists/*
COPY --from=builder /siphon /usr/local/bin/siphon
USER nobody
EXPOSE 8080
CMD ["/usr/local/bin/siphon"]
