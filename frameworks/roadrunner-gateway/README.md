# roadrunner-gateway

The gateway profiles for [roadrunner](https://github.com/arizona-framework/roadrunner), reported as `roadrunner`.
The server is built from [`frameworks/roadrunner`](../roadrunner); this directory only holds
the compose files and the edge configuration. Every service has the compose settings
that the profiles ask for: the host's network, pinned CPUs, `seccomp:unconfined` and
raised `memlock` and `nofile` limits. The server's pool has 256 connections to Postgres.

## Why a separate entry

`validate.sh` keeps an entry's standalone container running while it brings up
the compose stacks. The main `roadrunner` entry serves h2 on 8443 itself, so a
stack in the same entry could not bind its edge there. A compose-only entry gets
the ports to itself.

## gateway-64

- **proxy:** stock `nginx:1.27-alpine`. Terminates TLS and h2 on 8443, serves
  `/static/*` from `/data/static` with `gzip_static`, and proxies `/baseline2`,
  `/json` and `/async-db` to `127.0.0.1:8080` over HTTP/1.1 keepalive
- **server:** roadrunner with no certificates, so it listens in cleartext only
- CPU split 8/24 physical cores, the profile's own example; override with
  `PROXY_CPUSET` and `SERVER_CPUSET`

What `proxy/nginx.conf` sets to something else than nginx's default:

| Setting | Why |
|---|---|
| `worker_processes auto`, `worker_connections 65535`, `worker_rlimit_nofile 65535` | a worker for each CPU, with room for its share of the connections |
| `multi_accept on` | a worker takes all connections that wait, not one at a time |
| `sendfile on`, `keepalive_timeout 65`, `default_type application/octet-stream` | as in the `nginx.conf` that the image brings |
| `tcp_nopush on` | with `sendfile`, a file's headers and its beginning go out in one packet |
| `gzip_static on`, `gzip_vary on` | the `.gz` beside a file for clients that take it, and `Vary` to say so |
| `Cache-Control: no-cache` on `/static/*` | a client asks again before it uses its copy |
| `keepalive_requests 1000000` | a client keeps its connection for the whole run, as in other entries. The default is 1,000 |
| `keepalive 2048`, `keepalive_requests 100000`, `keepalive_timeout 300s` for the server, with HTTP/1.1 and no `Connection` header | each worker keeps up to 2,048 idle connections to the server, each for up to 100,000 requests and 300 idle seconds |
| `access_log off`, `error_log` from `warn` on | nothing is logged for each request |

## gateway-h3

- **proxy:** stock `caddy:2-alpine`. Terminates TLS on 8443 with h1, h2 and h3,
  serves `/static/*` with precompressed `.br`/`.gz` sidecars, and proxies
  everything else to `127.0.0.1:8080` over HTTP/1.1 keepalive
- **server:** the same roadrunner server
- CPU split 16/16 physical cores; override with `PROXY_CPUSET` and
  `SERVER_CPUSET`

What `proxy-h3/Caddyfile` sets to something else than Caddy's default:

| Setting | Why |
|---|---|
| `auto_https off`, `admin off` | the test brings the certificate, and nothing changes the configuration while it runs |
| `precompressed br gzip` | the `.br` or `.gz` beside a file for clients that take it |
| `keepalive 5m`, `keepalive_idle_conns 2048`, `keepalive_idle_conns_per_host 2048` | up to 2,048 idle connections to the server, each kept for up to 5 minutes |

## production-stack

- **edge:** stock `nginx:1.27-alpine`. TLS and h2 on 8443, `/static/*` from
  disk, `/public/*` straight to the server, `/api/*` through `auth_request` to
  the shared authsvc on every call. `proxy-production/nginx.conf` sets the same
  as `proxy/nginx.conf` above, and keeps up to 256 idle connections to the
  authsvc in the same way
- **cache:** `redis:7-alpine` with the seed entrypoint and a health check
- **authsvc:** built unmodified from `frameworks/_shared/authsvc`
- **server:** roadrunner, cache-aside in process over epgsql: an ETS table
  with `read_concurrency` and `write_concurrency => auto`, as many processes
  read and write it at once, 1 s TTL for items, 30 s for users.
  `POST /api/items/{id}` updates the row and drops the cached item
- CPU split edge 15, cache 1, authsvc 4, server 12 physical cores, the
  profile's reference split; override with `EDGE_CPUSET`, `CACHE_CPUSET`,
  `AUTH_CPUSET` and `SERVER_CPUSET`
