#!/bin/sh
# Regenerate core/htcpcp.cob from muro/htcpcp.muro.
# MURO_ROOT points to a murolang/muro checkout (default: ../muro).
# Pinned Muro version: v0.29.43 (commit 6303bb867ef97f58c5316df3fbdaf84de93d7be2).
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
MURO_ROOT=${MURO_ROOT:-"$ROOT/../muro"}
cd "$MURO_ROOT"
mix muro.check "$ROOT/muro/htcpcp.muro"
mix muro.emit "$ROOT/muro/htcpcp.muro" --backend cobol
mv "$ROOT/muro/htcpcp.cob" "$ROOT/core/htcpcp.cob"
echo "wrote $ROOT/core/htcpcp.cob"
