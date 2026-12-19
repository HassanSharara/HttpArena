# scripts/hackathon/lib.sh - what the December Hackathon's two scripts share. They reuse the
# main harness's libraries as they are (the container's lifecycle, the cpusets, gcannon, the
# CPU and memory sampler) and add the one profile, htcpcp, here, so nothing in scripts/ or
# scripts/lib/ knows about the hackathon but the one line in validate.sh and benchmark.sh
# that hands a hackathon entry (meta.json lists htcpcp in its tests) to these.

HK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HK_DIR/../lib/common.sh"
source "$HK_DIR/../lib/stats.sh"
source "$HK_DIR/../lib/system.sh"
source "$HK_DIR/../lib/framework.sh"
source "$HK_DIR/../lib/profiles.sh"
source "$HK_DIR/../lib/tools/gcannon.sh"

# The profile, in profiles.sh's format: no pipelining, 25 requests a connection (gcannon moves
# a connection to the next template when it reconnects, so the connections walk all of them),
# 4,096 connections (HK_CONNS: fewer, on a laptop), and a split of its own. A pot does little
# work per request, so on the usual half of the bench host the fastest pots run into what
# gcannon and the kernel can push through 4,096 connections, and tie there. The server gets
# 16 cores, CCX 0-3 with their SMT siblings (CPU N's sibling is N+64), and gcannon the other
# 48, CCX 4-15, with a thread for each of their 96 CPUs. On a box with fewer than 128 CPUs
# both keep the main harness's fallback: the server's cpuset does not fit, so it gets every
# CPU, and gcannon the upper half.
HK_SERVER_CPUS="${HK_SERVER_CPUS:-0-15,64-79}"
if [ "$_AVAIL_CORES" -ge 128 ]; then
    GCANNON_CPUS="${HK_GCANNON_CPUS:-16-63,80-127}"
    THREADS="${HK_THREADS:-96}"
    export GCANNON_CPUS
fi
PROFILES[htcpcp]="1|25|$HK_SERVER_CPUS|${HK_CONNS:-4096}|htcpcp"

HK_SEED="${HK_SEED:-2026}"          # the templates, and the placeholders' values in them
HK_TEMPLATES="${HK_TEMPLATES:-256}"
HK_DURATION="${HK_DURATION:-10s}"   # each measured run
HK_RUNS="${HK_RUNS:-3}"             # measured runs, the best kept, after one warm-up
HK_MIX_TOLERANCE="${HK_MIX_TOLERANCE:-0.03}"

# Does this entry take part? Its meta.json lists htcpcp in its tests.
hk_entry() {
    python3 -c 'import json,sys; sys.exit(0 if "htcpcp" in json.load(open(sys.argv[1])).get("tests", []) else 1)' \
        "$ROOT_DIR/frameworks/$1/meta.json" 2>/dev/null
}

# Wait for the server to answer a BREW, whatever it answers.
hk_wait_ready() {
    local i
    info "waiting for the pot..."
    for i in $(seq 1 60); do
        if curl -s -o /dev/null --max-time 2 -X BREW -H 'Content-Type: message/coffeepot' \
               --data-binary start "http://localhost:$PORT/pot-1"; then
            return 0
        fi
        if [ -z "$(docker ps -q --filter "name=^${CONTAINER_NAME}\$")" ]; then
            warn "the container exited"
            return 1
        fi
        sleep 1
    done
    warn "no answer on :$PORT after 60s"
    return 1
}
