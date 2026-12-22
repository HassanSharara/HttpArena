#!/usr/bin/env bash
set -eu

workers=$(nproc)
server=(granian --interface rsgi --host 0.0.0.0 --workers "$workers")

# Granian counts idle keep-alive sockets against each worker's connection cap.
"${server[@]}" --port 8080 --backpressure 32768 app:app &
http=$!
"${server[@]}" --port 8081 --backpressure 2048 \
    --ssl-certificate /certs/server.crt --ssl-keyfile /certs/server.key \
    --static-path-route /static --static-path-mount /data/static app:app &
https=$!

trap 'kill "$http" "$https" 2>/dev/null || true; wait' EXIT
trap 'exit 0' TERM INT
wait -n
