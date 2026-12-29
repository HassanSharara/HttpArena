#!/usr/bin/env bash
# Inside the container: one review of what is mounted at /review, as one JSON event per line on stdout, the
# answer last. progress.py reads them.
set -euo pipefail

# WebFetch has a small model read the pages, and Hetzner's API knows no Claude names
export ANTHROPIC_DEFAULT_HAIKU_MODEL="${REVIEW_MODEL:?}"

# --restricted: no settings files, so no hooks, and the file tools stay within the two directories.
# A CLAUDE.md the pull request brings along is no instruction either (CLAUDE_CODE_DISABLE_CLAUDE_MDS
# in the Dockerfile). --bare would cover both, but it takes an API key only, not the bearer
# token Hetzner's API wants.
# dontAsk: whatever is not allowed below is refused.
# No WebSearch: it runs on Anthropic's servers, and Hetzner's API has no such tools.
exec claude -p "Review pull request #${PR_NUMBER:?}." \
  --restricted --strict-mcp-config --no-session-persistence \
  --model "${REVIEW_MODEL:?}" --effort "${REVIEW_EFFORT:?}" \
  --system-prompt-file /opt/review/system-prompt.md \
  --mcp-config /opt/review/mcp.json \
  --add-dir /work \
  --tools "Read,Grep,Glob,Bash,WebFetch" \
  --allowedTools "Read,Grep,Glob,Bash,WebFetch,mcp__http-arena" \
  --permission-mode dontAsk \
  --output-format stream-json --verbose \
  --json-schema "$(cat /opt/review/schema.json)"
