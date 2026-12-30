FROM debian:bookworm-slim AS build

RUN apt-get -qq update && \
    apt-get -qy install --no-install-recommends \
        ca-certificates curl git make gcc libc6-dev libpq-dev libssl-dev pkg-config && \
    rm -rf /var/lib/apt/lists/*

ARG V_COMMIT=af32530305a7be7c1faae774b1c8d418e140f438
ARG VC_COMMIT=aaf7a08c4a3186b43bb827c01d7acb370d6539fd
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

ARG VIX_REF=e2c3da731c81662c7faba6af10e12d3c0c710d27
RUN mkdir -p /var/lib/v/vmodules && \
    git init -q /var/lib/v/vmodules/vix && cd /var/lib/v/vmodules/vix && \
    git remote add origin https://github.com/nunsez/vix && \
    git fetch --depth 1 origin ${VIX_REF} && \
    git checkout -q FETCH_HEAD

WORKDIR /app
COPY app.v json_doc.v delay.v ./
RUN v -cc gcc -prod -d vix_openssl -o server .

FROM debian:bookworm-slim
RUN apt-get -qq update && \
    apt-get -qy install --no-install-recommends libssl3 && \
    rm -rf /var/lib/apt/lists/*
COPY --from=build /app/server /server
ENV ADDR=0.0.0.0:8080 \
    DATASET=/data/dataset.json
EXPOSE 8080 8081
CMD ["/server"]
