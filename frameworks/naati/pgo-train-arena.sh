#!/bin/sh
set -eu

BIN="$1"
DIR="/tmp/arena-pgo-$$"
PORT_H1=19701
PORT_TLS=19702
PORT_H2C=19703
PORT_H23=19704
WRK="$(command -v wrk 2>/dev/null || find -L build -name wrk -type f -executable 2>/dev/null | head -n1 || true)"
CREATED_DATA_DIR=0
CREATED_DATA_FILE=0

cleanup() {
    if [ -f "$DIR/nginx.pid" ]; then
        kill -QUIT "$(cat "$DIR/nginx.pid")" 2>/dev/null || true
        sleep 0.4
        kill "$(cat "$DIR/nginx.pid")" 2>/dev/null || true
    fi
    if [ "$CREATED_DATA_FILE" -eq 1 ]; then
        rm -f /data/dataset.json
    fi
    if [ "$CREATED_DATA_DIR" -eq 1 ]; then
        rmdir /data 2>/dev/null || true
    fi
    rm -rf "$DIR"
}
trap cleanup EXIT

mkdir -p "$DIR/logs" "$DIR/static"
if [ ! -e /data/dataset.json ]; then
    if [ ! -d /data ]; then
        mkdir -p /data
        CREATED_DATA_DIR=1
    fi
    CREATED_DATA_FILE=1
    {
        printf '['
        i=1
        while [ "$i" -le 20 ]; do
            [ "$i" -gt 1 ] && printf ','
            printf '{"id":%d,"name":"Item %d","category":"cat%d","price":%d,"quantity":%d,"active":%s,"tags":["fast","web","v%d"],"rating":{"score":95,"count":120}}' \
                "$i" "$i" "$((i % 5))" "$((i * 100))" "$((i % 7 + 1))" "$([ $((i % 2)) -eq 0 ] && echo true || echo false)" "$i"
            i=$((i + 1))
        done
        printf ']\n'
    } > /data/dataset.json
fi

dd if=/dev/zero bs=1024 count=4 2>/dev/null | tr '\0' 'a' > "$DIR/static/app.js"
dd if=/dev/zero bs=1024 count=64 2>/dev/null | tr '\0' 'b' > "$DIR/static/big.bin"
dd if=/dev/zero bs=512 count=1 2>/dev/null | tr '\0' 'c' > "$DIR/static/small.css"
gzip -c "$DIR/static/app.js" > "$DIR/static/app.js.gz"
gzip -c "$DIR/static/big.bin" > "$DIR/static/big.bin.gz"
cp "$DIR/static/app.js.gz" "$DIR/static/app.js.br"
cp "$DIR/static/big.bin.gz" "$DIR/static/big.bin.br"

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
    -keyout "$DIR/key.pem" -out "$DIR/cert.pem" -days 1 -nodes -subj "/CN=localhost" 2>/dev/null

cat > "$DIR/nginx.conf" <<EOF
worker_processes 1;
pid $DIR/nginx.pid;
error_log /dev/null crit;
events { worker_connections 4096; multi_accept on; }
http {
    access_log off;
    server_tokens off;
    msie_padding off;
    etag off;
    ssl_prefer_server_ciphers on;
    ssl_conf_command Ciphersuites TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256;
    types {
        text/css css;
        application/javascript js;
        application/json json;
        application/octet-stream bin;
    }
    sendfile on;
    tcp_nopush on;
    tcp_nodelay on;
    keepalive_timeout 65;
    keepalive_requests 10000000;
    open_file_cache max=1000 inactive=20s;
    open_file_cache_valid 5s;
    open_file_cache_min_uses 1;
    open_file_cache_errors on;

    server {
        listen 127.0.0.1:$PORT_H1 reuseport;
        http2 on;
        location /json/ { gzip on; gzip_min_length 100; gzip_comp_level 1; gzip_types application/json; httparena; }
        location /static/ { root $DIR; brotli_static on; gzip_static on; }
        location / { httparena; }
    }

    server {
        listen 127.0.0.1:$PORT_TLS ssl reuseport;
        ssl_certificate $DIR/cert.pem;
        ssl_certificate_key $DIR/key.pem;
        ssl_protocols TLSv1.3;
        location /json/ { httparena; }
        location /static/ { root $DIR; brotli_static on; gzip_static on; }
        location / { httparena; }
    }

    server {
        listen 127.0.0.1:$PORT_H2C reuseport;
        http2 on;
        location / { httparena; }
    }

    server {
        listen 127.0.0.1:$PORT_H23 ssl reuseport;
        listen 127.0.0.1:$PORT_H23 quic reuseport rcvbuf=4m sndbuf=4m;
        http2 on;
        http3 on;
        http2_max_concurrent_streams 256;
        http2_chunk_size 16k;
        ssl_certificate $DIR/cert.pem;
        ssl_certificate_key $DIR/key.pem;
        ssl_protocols TLSv1.3;
        location /static/ { root $DIR; brotli_static on; gzip_static on; }
        location / { httparena; }
    }
}
EOF

"$BIN" -p "$DIR" -c "$DIR/nginx.conf"
sleep 0.3

for _ in $(seq 1 60); do
    curl -sf -H "Connection: close" "http://127.0.0.1:$PORT_H1/baseline11?a=10&b=20" >/dev/null
    curl -sf -X POST -d "42" -H "Connection: close" "http://127.0.0.1:$PORT_H1/baseline11?a=10&b=20" >/dev/null
    curl -sf -X POST -H "Transfer-Encoding: chunked" -d "7" "http://127.0.0.1:$PORT_H1/baseline11?a=3" >/dev/null
done
curl -sf --compressed "http://127.0.0.1:$PORT_H1/json/20?m=3" >/dev/null

if [ -n "$WRK" ]; then
    cat > "$DIR/pipe.lua" <<'LUA'
init = function(args)
   local r = {}
   for i = 1, 16 do
      r[i] = wrk.format(nil, "/pipeline")
   end
   req = table.concat(r)
end
request = function()
   return req
end
LUA
    cat > "$DIR/post.lua" <<'LUA'
wrk.method = "POST"
wrk.body   = "42"
wrk.headers["Content-Type"] = "text/plain"
LUA
    cat > "$DIR/post_chunked.lua" <<'LUA'
request = function()
   return "POST /baseline11?a=10&b=20 HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n42\r\n0\r\n\r\n"
end
LUA
    "$WRK" -t2 -c32 -d1s "http://127.0.0.1:$PORT_H1/baseline11?a=10&b=20" >/dev/null
    "$WRK" -t2 -c32 -d1s -s "$DIR/post.lua" "http://127.0.0.1:$PORT_H1/baseline11?a=10&b=20" >/dev/null
    "$WRK" -t2 -c32 -d1s -s "$DIR/post_chunked.lua" "http://127.0.0.1:$PORT_H1/baseline11?a=10&b=20" >/dev/null
    "$WRK" -t2 -c32 -d1s "http://127.0.0.1:$PORT_H1/pipeline" >/dev/null
    "$WRK" -t2 -c32 -d1s -s "$DIR/pipe.lua" "http://127.0.0.1:$PORT_H1/pipeline" >/dev/null
    "$WRK" -t2 -c32 -d1s -H "Accept-Encoding: gzip" "http://127.0.0.1:$PORT_H1/json/20?m=3" >/dev/null
fi

if command -v h2load >/dev/null 2>&1; then
    dd if=/dev/zero bs=1024 count=100 2>/dev/null | tr '\0' 'e' > "$DIR/echo100k.bin"
    h2load --h1 -t2 -c32 -D1 "https://127.0.0.1:$PORT_TLS/json/20?m=3" "https://127.0.0.1:$PORT_TLS/json/10?m=5" "https://127.0.0.1:$PORT_TLS/json/5?m=2" >/dev/null 2>&1 || true
    h2load --h1 -t2 -c16 -D1 "https://127.0.0.1:$PORT_TLS/static/big.bin" "https://127.0.0.1:$PORT_TLS/static/small.css" >/dev/null 2>&1 || true
    h2load --h1 -t2 -c16 -D1 -H "Accept-Encoding: br, gzip" "https://127.0.0.1:$PORT_TLS/static/app.js" "https://127.0.0.1:$PORT_TLS/static/big.bin" >/dev/null 2>&1 || true
    h2load --h1 -t2 -c16 -D1 -d "$DIR/echo100k.bin" "https://127.0.0.1:$PORT_TLS/echo" >/dev/null 2>&1 || true
    h2load -t2 -c16 -m64 -D1 "https://127.0.0.1:$PORT_H23/baseline2?a=10&b=20" >/dev/null 2>&1 || true
    h2load -t2 -c16 -m32 -D1 "https://127.0.0.1:$PORT_H23/static/big.bin" "https://127.0.0.1:$PORT_H23/static/small.css" >/dev/null 2>&1 || true
    h2load -t2 -c16 -m32 -D1 -H "Accept-Encoding: br, gzip" "https://127.0.0.1:$PORT_H23/static/app.js" "https://127.0.0.1:$PORT_H23/static/big.bin" >/dev/null 2>&1 || true
    h2load -t2 -c16 -m32 -D1 "http://127.0.0.1:$PORT_H2C/baseline2?a=10&b=20" >/dev/null 2>&1 || true
    h2load -t2 -c16 -m32 -D1 "http://127.0.0.1:$PORT_H2C/json/20?m=3" >/dev/null 2>&1 || true
fi

if curl --help all 2>/dev/null | grep -q -- '--http3-only'; then
    for _r in 1 2; do
        curl -sfk --http3-only -Z --parallel-max 64 \
            $(printf "https://127.0.0.1:$PORT_H23/baseline2?a=10&b=20 %.0s" $(seq 1 512)) \
            >/dev/null 2>&1 || true
    done
    curl -sfk --http3-only -Z --parallel-max 64 \
        $(printf "https://127.0.0.1:$PORT_H23/static/big.bin %.0s" $(seq 1 128)) \
        $(printf "https://127.0.0.1:$PORT_H23/static/small.css %.0s" $(seq 1 128)) \
        >/dev/null 2>&1 || true
    curl -sfk --http3-only -Z --parallel-max 64 -H "Accept-Encoding: br, gzip" \
        $(printf "https://127.0.0.1:$PORT_H23/static/app.js %.0s" $(seq 1 128)) \
        >/dev/null 2>&1 || true
fi

PID="$(cat "$DIR/nginx.pid")"
kill -QUIT "$PID"
i=0
while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 30 ]; do
    sleep 0.1
    i=$((i + 1))
done
