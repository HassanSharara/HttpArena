FROM debian:13-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl g++ libisal-dev libmimalloc-dev libssl-dev \
        liburing-dev libprotobuf-dev protobuf-compiler xmake && rm -rf /var/lib/apt/lists/*

WORKDIR /src
RUN curl -fsSL --retry 3 https://github.com/TabNahida/PACE/archive/5e08891e24e33a65b68671db4ad087add9429e3d.tar.gz -o pace.tar.gz \
    && echo "b8ff0caf8748628562d4708c85dfbb5f91c04f81fb53c6a9e98ae5ff898e3066  pace.tar.gz" | sha256sum -c - \
    && mkdir pace && tar -xf pace.tar.gz --strip-components=1 -C pace
RUN curl -fsSL --retry 3 https://github.com/ibireme/yyjson/archive/refs/tags/0.12.0.tar.gz -o yyjson.tar.gz \
    && echo "b16246f617b2a136c78d73e5e2647c6f1de1313e46678062985bdcf1f40bb75d  yyjson.tar.gz" | sha256sum -c - \
    && tar -xf yyjson.tar.gz --strip-components=2 yyjson-0.12.0/src/yyjson.c yyjson-0.12.0/src/yyjson.h

ENV XMAKE_ROOT=y XMAKE_STATS=false
ARG JOBS=4
COPY xmake.lua *.cpp *.hpp benchmark.proto ./
RUN protoc --cpp_out=. benchmark.proto \
    && xmake f -y -m release --tls=y --http2=y --http3=y --uring=y --http_client=n --webtransport=n \
        --resource_profile=balanced \
    && xmake build -j "$JOBS" arena && cp build/linux/*/release/arena /server && strip /server

FROM debian:13-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
        libisal2 libmimalloc3 libprotobuf-lite32t64 libssl3t64 libstdc++6 liburing2 \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /server /server
ENV PACE_IO_BACKEND=io_uring
ENTRYPOINT ["/server"]
