# pot.cbl -> cobolpp (COBOL++ to plain COBOL) -> GnuCOBOL 3.2 -> one binary
FROM rust:1-slim-trixie AS tool
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates \
 && rm -rf /var/lib/apt/lists/*
ARG COBOLPP_REV=581f2d6b31b7a5052254fc286877abf8e31373a6
RUN cargo install -q --locked --git https://github.com/cobolverse/cobolpp --rev $COBOLPP_REV --root /tool

FROM ubuntu:26.04 AS build
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gnucobol3 gcc libc6-dev \
 && rm -rf /var/lib/apt/lists/*
COPY --from=tool /tool/bin/cobolpp /usr/local/bin/cobolpp
WORKDIR /src
COPY pot.cbl .
RUN cobolpp pot.cbl -o pot.cob \
 && cobc -x -O2 -fstatic-call -o pot pot.cob

FROM ubuntu:26.04
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libcob4t64 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/pot /pot
EXPOSE 8080
CMD ["/pot"]
