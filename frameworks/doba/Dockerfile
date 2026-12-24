FROM ubuntu:24.04 AS build

ARG DOBA_REF=v0.2.0
ARG DOBA_HTTPARENA_NATIVE=ON
ARG DOBA_HTTPARENA_IPO=OFF
ARG DOBA_HTTPARENA_GZIP_LEVEL=1

RUN test -n "$DOBA_REF" || \
    (echo "Set DOBA_REF to a middleware-enabled doba tag or commit" >&2; exit 1)

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       ca-certificates \
       cmake \
       g++ \
       make \
       libssl-dev \
    && rm -rf /var/lib/apt/lists/*

ADD "https://github.com/martianlabs/doba.git#${DOBA_REF}" /doba

WORKDIR /source
COPY CMakeLists.txt main.cpp ./

RUN cmake -S . -B /build \
      -DCMAKE_BUILD_TYPE=Release \
      -DDOBA_HTTPARENA_FULL=ON \
      -DDOBA_HTTPARENA_NATIVE=${DOBA_HTTPARENA_NATIVE} \
      -DDOBA_HTTPARENA_IPO=${DOBA_HTTPARENA_IPO} \
      -DDOBA_HTTPARENA_GZIP_LEVEL=${DOBA_HTTPARENA_GZIP_LEVEL} \
      -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
      -DDOBA_INCLUDE_DIR=/doba/include \
    && cmake --build /build --config Release --parallel

FROM ubuntu:24.04

RUN apt-get update \
    && apt-get install -y --no-install-recommends libssl3t64 \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build /build/doba_httparena_http_v11 /server
COPY --from=build \
  /build/build-info-Release.txt \
  /build/compile_commands.json \
  /usr/local/share/doba-httparena/
COPY --from=build \
  /build/_deps/httparena_glaze-src/LICENSE \
  /usr/local/share/licenses/glaze/LICENSE
COPY --from=build \
  /build/_deps/httparena_libdeflate-src/COPYING \
  /usr/local/share/licenses/libdeflate/COPYING

EXPOSE 8080 8081

ENTRYPOINT ["/server"]
