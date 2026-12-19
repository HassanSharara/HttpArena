# Necronomicon, an HTTP/1.1 framework in COBOL, built from its repository at a pinned
# commit; GnuCOBOL 3.2 from Debian trixie, the base image pinned by tag and digest and
# the compiler by package version. Only the application - routes and handlers - lives
# in this entry.
FROM debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends gnucobol3=3.2-3 make curl ca-certificates \
      libssl-dev libisal-dev \
 && rm -rf /var/lib/apt/lists/*
ARG NECRONOMICON_COMMIT=a2e3287cb5c27fa8be79e54068da0297ea5686ed
RUN mkdir -p /src/necronomicon \
 && curl -LSs "https://github.com/MDA2AV/Necronomicon/archive/${NECRONOMICON_COMMIT}.tar.gz" \
      | tar --strip-components=1 -xz -C /src/necronomicon \
 && make -C /src/necronomicon
WORKDIR /src/app
COPY app.cob dataset.cpy ./
# the framework's own flags: -fstatic-call makes a CALL "socket" or "nec-write" a
# plain C call, -fno-tree-slp-vectorize keeps gcc from slowing every PERFORM's return
RUN cobc -x -free -O2 -fstatic-call -I /src/necronomicon/copy -I . -A -Wno-builtin-declaration-mismatch \
      -A -fno-tree-slp-vectorize \
      -o arena app.cob /src/necronomicon/build/libnecronomicon.a -lisal -lssl -lcrypto

FROM debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
RUN apt-get update \
 && apt-get install -y --no-install-recommends libcob4t64=3.2-3 libssl3t64 libisal2 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/app/arena /arena
EXPOSE 8080 8081
CMD ["/arena"]
