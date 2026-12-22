FROM ubuntu:24.04 AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates cmake ninja-build git g++-14 libssl-dev zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*
RUN apt-get update && apt-get install -y --no-install-recommends liburing-dev libisal-dev python3 openssl \
    && rm -rf /var/lib/apt/lists/*

ARG CINATRA_REF=05eb41c042dd0ff7c147362e66f917aff436c107
WORKDIR /src/cinatra
RUN git init . \
    && git remote add origin https://github.com/qicosmos/cinatra.git \
    && git fetch --depth 1 origin ${CINATRA_REF} \
    && git checkout --detach FETCH_HEAD \
    && git submodule update --init --depth 1 iguana
RUN cmake -S benchmark/httparena -B build -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_CXX_COMPILER=g++-14 \
        -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=ON \
        -DHTTPARENA_X86_64_V3=ON \
        -DHTTPARENA_FILE_IO_URING=ON \
        -DHTTPARENA_ISAL=ON \
        -DHTTPARENA_LIBDEFLATE=ON \
        -DHTTPARENA_OPENSSL_SOCKET_BIO=ON \
        -DHTTPARENA_PICOTLS_TLS=ON \
        -DHTTPARENA_TLS_BUFFERING=ON \
        "-DCMAKE_CXX_FLAGS=-fprofile-generate=/tmp/cinatra-pgo -fprofile-update=atomic" \
    && cmake --build build -j3 \
    && python3 benchmark/httparena/train.py build/bin/httparena_server \
    && cmake -S benchmark/httparena -B build \
        "-DCMAKE_CXX_FLAGS=-fprofile-use=/tmp/cinatra-pgo -fprofile-correction" \
    && cmake --build build -j3 \
    && strip build/bin/httparena_server

FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends \
        libstdc++6 libssl3t64 zlib1g \
    && rm -rf /var/lib/apt/lists/*
RUN apt-get update && apt-get install -y --no-install-recommends liburing2 libisal2 \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/cinatra/build/bin/httparena_server /server
EXPOSE 8080 8081
ENTRYPOINT ["/server"]
