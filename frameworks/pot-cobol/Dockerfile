# GnuCOBOL 3.2 from Debian trixie: the base image pinned by tag and digest, the compiler
# and its runtime library by package version.
FROM debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends gnucobol3=3.2-3 \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY pot.cob .
# -fstatic-call: a CALL "socket" compiles to a plain C call into the C library
RUN cobc -x -free -O2 -fstatic-call -o pot pot.cob

FROM debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
RUN apt-get update \
 && apt-get install -y --no-install-recommends libcob4t64=3.2-3 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/pot /pot
EXPOSE 8080
CMD ["/pot"]
