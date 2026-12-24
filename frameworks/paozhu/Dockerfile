# paozhu — HttpArena entry
#
# A build stage fetches the pinned upstream framework source and compiles the
# app, then a runtime stage whose CMD is the server. paozhu is not a
# linkable library: the application *is* a paozhu project, so its build graph
# comes from the pinned src/CMakeLists.txt — a snapshot of the upstream file
# with ENABLE_BENCHMARK=ON and the foreground main_docker.cpp entry baked in.

# Both stages use ubuntu:26.04 (resolute LTS). Ubuntu's OpenSSL runtime package
# is libssl3t64 (Debian calls it libssl3), and apt sources use the deb822
# /etc/apt/sources.list.d/ubuntu.sources format.
FROM ubuntu:26.04 AS build

# Optional apt mirror for networks where the default mirrors are slow; empty
# keeps the distro default, e.g. --build-arg APT_MIRROR=mirrors.aliyun.com
# (Ubuntu mirrors expose the pool as <mirror>/ubuntu, Debian as <mirror>/debian).
ARG APT_MIRROR=""
RUN if [ -n "$APT_MIRROR" ]; then \
        find /etc/apt \( -name '*.sources' -o -name 'sources.list' \) -type f | \
            xargs -r sed -i \
                -e "s|deb.debian.org/debian|${APT_MIRROR}/debian|g" \
                -e "s|http://archive.ubuntu.com/ubuntu|${APT_MIRROR}/ubuntu|g" \
                -e "s|https://archive.ubuntu.com/ubuntu|${APT_MIRROR}/ubuntu|g" \
                -e "s|http://security.ubuntu.com/ubuntu|${APT_MIRROR}/ubuntu|g" \
                -e "s|https://security.ubuntu.com/ubuntu|${APT_MIRROR}/ubuntu|g"; \
    fi

RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        cmake \
        curl \
        ca-certificates \
        unzip \
        libssl-dev \
        zlib1g-dev \
        libbrotli-dev \
        binutils-gold \
    && rm -rf /var/lib/apt/lists/*

# Pinned so mini_project.sh, the controller generator and the CMake entry point
# stay in sync with the scaffold this entry was written against.
ARG PAOZHU_REF=2c0384f3721e391ab2cb95f99f3c3e72b31289d2
WORKDIR /paozhu
# Prefer a source archive shipped in the build context (offline / slow-GitHub
# environments); otherwise fetch the pinned revision from codeload. The direct
# codeload URL avoids github.com's /archive/ 302, which some networks block.
COPY . /ctx/
RUN if [ -f /ctx/vendor/paozhu-src.tar.gz ]; then \
        tar --strip-components=1 -xzf /ctx/vendor/paozhu-src.tar.gz; \
    else \
        curl -LSs "https://codeload.github.com/hggq/paozhu/tar.gz/${PAOZHU_REF}" | \
            tar --strip-components=1 -xz; \
    fi

# Upstream's clean-project initializer empties the ORM/view/demo layers and
# leaves only the framework core; paozhu_pre (run by CMake at build time)
# regenerates the router table from controller/src/*.cpp. The pinned copy in
# src/ carries one fix (still needed at 71305087): its Step 2 aborts under
# `set -e` when `grep -c` finds no RBAC markers in the stripped entry points.
COPY src/mini_project.sh /paozhu/mini_project.sh
RUN bash mini_project.sh && \
    rm -f controller/src/*.cpp && \
    unzip -q -o asio.zip

COPY src/controller/ /paozhu/controller/
# The /json and /async-db bodies are paozhu JSON reflection types; the build
# below runs paozhu_cli json to generate their json_encode / json_decode.
COPY src/libs/types/arena_json.h /paozhu/libs/types/arena_json.h
COPY src/libs/types/arena_json_view.h /paozhu/libs/types/arena_json_view.h
COPY src/view/ /paozhu/view/
COPY src/viewsrc/ /paozhu/viewsrc/
COPY src/conf/ /paozhu/conf/

# WebSocket /ws echo comes from the pinned PAOZHU_REF source: it ships
# websockets/arena_ws_echo.hpp and the is_binary flag in vendor/httpserver.
# src/mini_project.sh registers key "ws" and keeps that handler while emptying
# the demo directories, so no framework files are copied over the source tree.

# A macOS-created build context can carry AppleDouble ._* sidecars. CMake globs
# every .cpp under controller/src, so ._arena.cpp would be compiled as C++.
RUN find /paozhu/controller /paozhu/conf -type f -name '._*' -delete && \
    find /paozhu/controller /paozhu/conf -type f -name '.DS_Store' -delete

# src/CMakeLists.txt already defaults ENABLE_BENCHMARK to ON and compiles
# startup/main_docker.cpp in every config, so no build-time patching is needed.
COPY src/CMakeLists.txt /paozhu/CMakeLists.txt
# The foreground entry itself is pinned too: it resolves argv[1] to the single
# conf file and installs the SIGTERM handler.
COPY src/startup/main_docker.cpp /paozhu/startup/main_docker.cpp
# Benchmark-specific HTTP/2 send-ring parameters (32 slots / 24 backpressure / 24 feed).
# Override the upstream header so these macros are actually compiled in. Requires the
# matching 32-slot http2_ring_queue.h/.cpp in the source tree: upstream 49e4b815 hardcodes
# a 16-slot ring, and this header alone cannot change its capacity.
COPY cost_define.h /paozhu/common/cost_define.h
# paozhu_cli 是两个代码生成器：
#   - json: 扫描 libs/ 下带 @reflect 注解的 struct，生成 *_jsonreflect.cpp 和
#          common/json_reflect_headers.h
#   - view: 扫描 view/*.htm 模板，生成 viewsrc/ 下的 C++ 渲染函数
# server 构建时通过 CMake 的 CONFIGURE_DEPENDS globs 自动拾取新产物。
RUN cmake -B build -S . \
      -DCMAKE_BUILD_TYPE=Release \
      -DENABLE_LTO=ON \
      -DCMAKE_CXX_FLAGS="-O3 -march=native" && \
    cmake --build build --target paozhu_cli -j"$(nproc)" && \
    ./bin/paozhu_cli json && \
    test -f libs/types/arena_json_jsonreflect.cpp && \
    ./bin/paozhu_cli view && \
    test -f viewsrc/view/techempower/fortunes.cpp && \
    cmake --build build -j"$(nproc)"

FROM ubuntu:26.04

# ARGs are stage-scoped: re-declare so the mirror rewrite below sees the value.
ARG APT_MIRROR=""
RUN if [ -n "$APT_MIRROR" ]; then \
        find /etc/apt \( -name '*.sources' -o -name 'sources.list' \) -type f | \
            xargs -r sed -i \
                -e "s|deb.debian.org/debian|${APT_MIRROR}/debian|g" \
                -e "s|http://archive.ubuntu.com/ubuntu|${APT_MIRROR}/ubuntu|g" \
                -e "s|https://archive.ubuntu.com/ubuntu|${APT_MIRROR}/ubuntu|g" \
                -e "s|http://security.ubuntu.com/ubuntu|${APT_MIRROR}/ubuntu|g" \
                -e "s|https://security.ubuntu.com/ubuntu|${APT_MIRROR}/ubuntu|g"; \
    fi

RUN apt-get update && apt-get install -y --no-install-recommends \
        libssl3t64 \
        zlib1g \
        libbrotli1 \
        libstdc++6 \
        ca-certificates \
        curl \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY --from=build /paozhu/bin/paozhu /server
# httpserver::run() prefers <cwd>/conf/server.conf. The single instance loads
# this file and owns all four configured listeners.
COPY --from=build /paozhu/conf/server.conf    /app/conf/server.conf
COPY --from=build /paozhu/conf/dh4096.pem     /app/conf/dh4096.pem
COPY src/conf/openssl.cnf /app/conf/openssl.cnf
# Rendered by entrypoint.sh into /app/conf/orm.conf when the harness injects
# DATABASE_URL. Kept as .tpl so startup_orm_init() never sees the placeholders.
COPY src/conf/orm.conf /app/conf/orm.conf.tpl
COPY src/entrypoint.sh /entrypoint.sh

RUN mkdir -p /data/static /app/module/view /app/module/controller \
             /app/models /app/orm /app/view /app/temp /app/log /app/cache \
             /app/plugins /app/libs && \
    printf 'Hello World! Paozhu\n' > /data/index.html && \
    chmod +x /entrypoint.sh

# Keeps the harness' RSA-2048 certificate while refusing TLS < 1.2 and the
# weak cipher families the TLS quality probe asks about.
ENV OPENSSL_CONF=/app/conf/openssl.cnf
EXPOSE 8080 8081 8082 8443
ENTRYPOINT ["/entrypoint.sh"]
