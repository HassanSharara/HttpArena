# pot.cbl -> ourobol (a COBOL compiler written in COBOL) -> C -> cc -> one binary
# ourobol bootstraps with gcobol 16, then builds itself. The pinned commit is on ourobol's
# main: cobolverse/ourobol#16, which added CALL of C functions.
FROM ubuntu:26.04 AS build
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gcobol-16 gcc make libc6-dev git ca-certificates \
 && rm -rf /var/lib/apt/lists/*
ARG OUROBOL_REV=ec67f081edd70e9d0f6fd77c211885eb97920702
RUN git clone -q https://github.com/cobolverse/ourobol /ourobol \
 && git -C /ourobol checkout -q $OUROBOL_REV \
 && make -C /ourobol
WORKDIR /src
COPY pot.cbl .
RUN CFLAGS="-O3 -march=x86-64-v3" /ourobol/bin/ourobol pot.cbl -o pot

FROM ubuntu:26.04
COPY --from=build /src/pot /pot
EXPOSE 8080
CMD ["/pot"]
