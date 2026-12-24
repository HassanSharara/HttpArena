#!/bin/sh
# Regenerate core/htcpcp.cob from muro/htcpcp.muro.
# MURO_ROOT is the emit-cobol worktree (default: ../muro-cobol).
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
MURO_ROOT=${MURO_ROOT:-"$ROOT/../muro-cobol"}
cd "$MURO_ROOT"
mix muro.check "$ROOT/muro/htcpcp.muro"
mix muro.emit "$ROOT/muro/htcpcp.muro" --backend cobol
mv "$ROOT/muro/htcpcp.cob" "$ROOT/core/htcpcp.cob"
echo "wrote $ROOT/core/htcpcp.cob"
