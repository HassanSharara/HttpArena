#!/bin/sh
# Build the server for this machine. Linux images pass -D LINUX from the Dockerfile.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/build"
cobc -x -free -O2 -fstatic-call -o "$ROOT/build/server" \
    "$ROOT/host/server.cob" "$ROOT/host/sys.c" "$ROOT/core/htcpcp.cob"
echo "wrote $ROOT/build/server"
