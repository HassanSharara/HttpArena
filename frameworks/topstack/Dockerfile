FROM gcc:14.2.0 AS build
WORKDIR /build
RUN apt-get update && apt-get install -y --no-install-recommends libssl-dev && rm -rf /var/lib/apt/lists/*
RUN set -eu; \
    fetch() { git init -q "$1"; git -C "$1" fetch --depth 1 "https://github.com/$2.git" "$3"; git -C "$1" checkout -q FETCH_HEAD; test "$(git -C "$1" rev-parse HEAD)" = "$3"; }; \
    fetch ur axboe/liburing 08468cc3830185c75f9e7edefd88aa01e5c2f8ab; \
    fetch ts sceptern/topstack 252b88dafc1cffe17d3fbc23e65d3d5e7f060b20; \
    fetch pico h2o/picohttpparser dd573d8fa9264c646a400e96ce9f07dea6f156e4; \
    fetch yy ibireme/yyjson 8b4a38dc994a110abaec8a400615567bd996105f
RUN cd ur && ./configure --prefix=/build/ur/out && make -j4 -C src && make -C src install
RUN gcc -O3 -c pico/picohttpparser.c yy/src/yyjson.c
COPY server.cpp *.hpp ./
RUN g++ -std=c++20 -pthread -Its/include -Ipico -Iyy/src -Iur/out/include server.cpp picohttpparser.o yyjson.o \
    -O3 -DNDEBUG -Wall ur/out/lib/liburing.a -lssl -lcrypto -static-libstdc++ -static-libgcc -o server
FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends libssl3 && rm -rf /var/lib/apt/lists/*
COPY --from=build /build/server /server
EXPOSE 8080 8081
ENTRYPOINT ["/server"]
CMD ["local"]
