#!/bin/sh
# Verify that core/htcpcp.cob is byte-identical to fresh Muro COBOL emitter
# output from muro/htcpcp.muro. Exits non-zero if a single byte differs.
# MURO_ROOT points to a murolang/muro checkout (default: ../muro).
# Pinned Muro version: v0.29.43 (commit 6303bb867ef97f58c5316df3fbdaf84de93d7be2).
set -eu
PINNED_MURO_VERSION="v0.29.43"
PINNED_MURO_COMMIT="6303bb867ef97f58c5316df3fbdaf84de93d7be2"
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
MURO_ROOT=${MURO_ROOT:-"$ROOT/../muro"}
if [ ! -d "$MURO_ROOT" ]; then
    echo "check_emitted: MURO_ROOT not found: $MURO_ROOT" >&2
    exit 2
fi
if command -v git >/dev/null 2>&1 && git -C "$MURO_ROOT" rev-parse --verify HEAD >/dev/null 2>&1; then
    ACTUAL_COMMIT=$(git -C "$MURO_ROOT" rev-parse HEAD)
    if [ "$ACTUAL_COMMIT" != "$PINNED_MURO_COMMIT" ]; then
        echo "check_emitted: note: MURO_ROOT is at $ACTUAL_COMMIT (pinned $PINNED_MURO_VERSION is $PINNED_MURO_COMMIT)" >&2
    fi
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/muro/htcpcp.muro" "$TMP/htcpcp.muro"
(
    cd "$MURO_ROOT"
    mix muro.check "$TMP/htcpcp.muro"
    mix muro.emit "$TMP/htcpcp.muro" --backend cobol
)
if cmp -s "$TMP/htcpcp.cob" "$ROOT/core/htcpcp.cob"; then
    echo "check_emitted: PASS (core/htcpcp.cob is byte-identical to fresh muro emit output; pinned $PINNED_MURO_VERSION $PINNED_MURO_COMMIT)"
else
    echo "check_emitted: FAIL (core/htcpcp.cob differs from fresh muro emit output)" >&2
    cmp "$TMP/htcpcp.cob" "$ROOT/core/htcpcp.cob" >&2 || true
    exit 1
fi
