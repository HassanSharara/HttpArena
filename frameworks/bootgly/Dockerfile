# Multi-stage: PHP 8.6 runtime (native Io\Poll event loop) + Bootgly kit (framework, Console & Web platforms, zz-bootgly.ini)
ARG BOOTGLY_KIT=bootgly/bootgly.kit:1.5.5
FROM ${BOOTGLY_KIT} AS kit

FROM php:8.6-cli-bookworm

# Native extensions matching bootgly.kit/Dockerfile (opcache is built into PHP 8.5+)
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends libonig-dev; \
    docker-php-ext-install -j"$(nproc)" pcntl sockets shmop sysvshm sysvsem mbstring; \
    apt-get purge -y libonig-dev; \
    rm -rf /var/lib/apt/lists/*

# Framework, Console/Web platforms, and production OPcache/JIT tuning from the pinned kit image
COPY --from=kit /bootgly /bootgly
COPY --from=kit /usr/local/etc/php/conf.d/zz-bootgly.ini /usr/local/etc/php/conf.d/zz-bootgly.ini
# Raise per-worker PHP memory_limit for CON-1M (~16k+ sockets/worker across 64 cores)
# while staying inside both CON-1M (96 GiB / 64w) and resilience (4 GiB / 2w) container limits
RUN printf 'memory_limit=1G\n' > /usr/local/etc/php/conf.d/zz-httparena.ini

# Runtime identity, global CLI symlink, and storage permissions matching bootgly.kit/Dockerfile
RUN groupadd --system bootgly && \
    useradd --system --gid bootgly --home-dir /bootgly --shell /usr/sbin/nologin bootgly && \
    ln -s /bootgly/bootgly /usr/local/bin/bootgly && \
    chown bootgly:bootgly /bootgly/storage/logs /bootgly/storage/sessions && \
    chmod 0700 /bootgly/storage/sessions

WORKDIR /bootgly
ENV BOOTGLY_DOCKER=1
STOPSIGNAL SIGTERM

# The project registry and the HttpArena project, baked into the kit's projects/
COPY projects/ /bootgly/projects/

# The server, in the foreground
ENTRYPOINT ["/bootgly/Bootgly/@/__docker__/entrypoint.sh"]
CMD ["project", "HttpArena", "start", "-f"]
