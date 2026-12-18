#!/usr/bin/env bash
set -euo pipefail

JAVA_OPTS=(
  -server
  -Xms4g
  -XX:+UseG1GC
  -XX:+AlwaysPreTouch
  --enable-native-access=ALL-UNNAMED
  -Dio.netty.leakDetection.level=disabled
  -Dio.netty.buffer.checkBounds=false
  -Dio.netty.buffer.checkAccessible=false
)

APP_ARGS=(
  start
  --import org.tinystruct.system.NettyHttpServer
  --import httparena.Benchmark
  --server-port 8080
  --h2c-port 8082
  --logging.enabled false
)

if [[ -f /certs/server.crt && -f /certs/server.key ]]; then
  APP_ARGS+=(
    --ssl-port 8081
    --h2-port 8443
    --ssl-cert /certs/server.crt
    --ssl-key /certs/server.key
  )
fi

exec java "${JAVA_OPTS[@]}" \
  -cp "target/classes:lib/*" \
  org.tinystruct.system.Dispatcher \
  "${APP_ARGS[@]}"
