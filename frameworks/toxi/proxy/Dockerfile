# Stock Caddy. One image covers gateway-64 and gateway-h3: the same bind
# answers TCP and UDP on 8443.
FROM caddy:2-alpine

COPY Caddyfile /etc/caddy/Caddyfile

EXPOSE 8443/tcp 8443/udp

CMD ["caddy", "run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]
