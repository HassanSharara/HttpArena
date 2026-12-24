FROM debian:bookworm-slim AS build

RUN apt-get -qq update && \
    apt-get -qy install --no-install-recommends \
        ca-certificates curl git make gcc libc6-dev libpq-dev pkg-config && \
    rm -rf /var/lib/apt/lists/*

# V 0.5.3 at commit 9118ffb, the compiler version this entry is built with.
ARG V_COMMIT=9118ffbc1c261f04b065e324ad2abaa2f5e9ae72
ARG VC_COMMIT=9002ea40aa64d6f2f1b110f4a37c61d433e571b7
RUN git init -q /opt/v && cd /opt/v && \
    git remote add origin https://github.com/vlang/v && \
    git fetch --depth 1 origin ${V_COMMIT} && \
    git checkout -q FETCH_HEAD && \
    git init -q /opt/v/vc && cd /opt/v/vc && \
    git remote add origin https://github.com/vlang/vc && \
    git fetch --depth 1 origin ${VC_COMMIT} && \
    git checkout -q FETCH_HEAD && \
    cd /opt/v && \
    make local=1
ENV PATH=/opt/v:$PATH

# vix is pinned to the v0.3.1 release.
ARG VIX_REF=72a03e555d36e39406f7266a3ef052df25388035
RUN mkdir -p /var/lib/v/vmodules && \
    git init -q /var/lib/v/vmodules/vix && cd /var/lib/v/vmodules/vix && \
    git remote add origin https://github.com/nunsez/vix && \
    git fetch --depth 1 origin ${VIX_REF} && \
    git checkout -q FETCH_HEAD

WORKDIR /app
COPY app.v db.v json_doc.v ./
RUN v -cc gcc -prod -o server .

FROM debian:bookworm-slim
RUN apt-get -qq update && \
    apt-get -qy install --no-install-recommends libpq5 && \
    rm -rf /var/lib/apt/lists/*
COPY --from=build /app/server /server
ENV ADDR=0.0.0.0:8080 \
    DATASET=/data/dataset.json \
    MAX_CONNS=65536
EXPOSE 8080
CMD ["/server"]
