# GnuCOBOL 3.2 from Debian trixie. The compiler stays in the build stage.
FROM debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS build
RUN apt-get update \
 && apt-get install -y --no-install-recommends gnucobol3=3.2-3 \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY core/htcpcp.cob core/htcpcp.cob
COPY host/server.cob host/server.cob
COPY host/sys.c host/sys.c
# -D LINUX selects the Linux socket constants in host/server.cob.
# -fstatic-call turns CALL "socket" into a direct libc call.
RUN cobc -x -free -O2 -fstatic-call -D LINUX \
    -o server host/server.cob host/sys.c core/htcpcp.cob

FROM debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
RUN apt-get update \
 && apt-get install -y --no-install-recommends libcob4t64=3.2-3 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/server /server
EXPOSE 8080
CMD ["/server"]
