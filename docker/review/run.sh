#!/usr/bin/env bash
# Review the bundle in a container. Usage: run.sh <bundle directory> <result file>
# Environment: HETZNER_INFERENCE_TOKEN, PR_NUMBER; optional REVIEW_MODEL, REVIEW_EFFORT, REVIEW_TIMEOUT.
set -euo pipefail

bundle=$(realpath "$1")
result=$2
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
: "${HETZNER_INFERENCE_TOKEN:?}" "${PR_NUMBER:?}"

id="arena-review-${GITHUB_RUN_ID:-local}-$$"
resume=
cleanup() {
  [ -z "$resume" ] || echo "::$resume::"
  docker rm -fv "$id" "$id-proxy" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "Preparing the agent ..."
docker build -q -t arena-review "$here" >/dev/null
docker network create "$id" >/dev/null

# the token goes by name, so it is on no command line
docker run -d --name "$id-proxy" --network "$id" --network-alias proxy \
  -e HETZNER_INFERENCE_TOKEN -e NGINX_ENVSUBST_FILTER='^HETZNER_INFERENCE_TOKEN$' \
  -v "$here/proxy.conf.template:/etc/nginx/templates/default.conf.template:ro" \
  nginx:1.29-alpine >/dev/null

# What the agent does is shown as it happens, and is not to be taken for commands to the runner.
echo "The agent reviews pull request #$PR_NUMBER. This takes some minutes."
if [ -n "${GITHUB_ACTIONS:-}" ]; then
  resume=$(openssl rand -hex 16)
  echo "::stop-commands::$resume"
fi

# The agent may use the internet, to read the framework's source. It gets no secret, no Docker
# socket and nothing of the host but the bundle, read-only.
# Its ANTHROPIC_AUTH_TOKEN is a placeholder: Claude Code wants one, and the proxy replaces it.
timeout --kill-after=30s "${REVIEW_TIMEOUT:-50m}" \
  docker run --name "$id" --network "$id" \
    --cap-drop ALL --security-opt no-new-privileges --pids-limit 512 --memory 4g \
    -e ANTHROPIC_BASE_URL=http://proxy:8080 -e ANTHROPIC_AUTH_TOKEN=placeholder \
    -e PR_NUMBER -e REVIEW_MODEL="${REVIEW_MODEL:-Qwen/Qwen4-35B-A3B}" -e REVIEW_EFFORT="${REVIEW_EFFORT:-low}" \
    -v "$bundle:/review:ro" \
    arena-review | python3 -I "$here/progress.py" "$result"
