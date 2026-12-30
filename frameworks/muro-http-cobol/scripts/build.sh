#!/bin/sh
# Build the pure COBOL server for this machine.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/build"
OS=$(uname -s)
ARCH=$(uname -m)
if [ "$OS" = "Linux" ]; then
    ARCH_FLAG=""
    CC_FLAGS=""
    case "$ARCH" in
        aarch64|arm64) ARCH_FLAG="-D ARM64" ;;
        x86_64|amd64) CC_FLAGS="-march=x86-64-v2 -mtune=znver2 -fno-plt" ;;
    esac
    PGO_DIR="$ROOT/build/pgo"
    rm -rf "$PGO_DIR"
    mkdir -p "$PGO_DIR"
    cobc -x -free -O3 -fstatic-call -D LINUX $ARCH_FLAG \
        --save-temps="$PGO_DIR" \
        -A "${CC_FLAGS:+$CC_FLAGS }-fprofile-generate=$PGO_DIR" \
        -Q "-fprofile-generate=$PGO_DIR" \
        -o "$PGO_DIR/server-gen" "$ROOT/host/server.cob" "$ROOT/core/htcpcp.cob"
    python3 "$ROOT/scripts/pgo_train.py" "$PGO_DIR/server-gen"
    cobc -x -free -O3 -fstatic-call -D LINUX $ARCH_FLAG \
        --save-temps="$PGO_DIR" \
        -A "${CC_FLAGS:+$CC_FLAGS }-flto -fprofile-use=$PGO_DIR -fprofile-correction" \
        -Q "-flto -fprofile-use=$PGO_DIR" \
        -o "$ROOT/build/server" "$ROOT/host/server.cob" "$ROOT/core/htcpcp.cob"
    rm -rf "$PGO_DIR"
else
    cobc -x -free -O3 -fstatic-call \
        -o "$ROOT/build/server" "$ROOT/host/server.cob" "$ROOT/host/sys.c" "$ROOT/core/htcpcp.cob"
fi
echo "wrote $ROOT/build/server"
