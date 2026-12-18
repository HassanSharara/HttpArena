# scripts/lib/tools/gcannon.sh — gcannon (io_uring) dispatch + parse.
#
# gcannon handles HTTP/1.1, --raw multi-template rotation, --ws WebSocket,
# and gRPC plaintext (indirectly via -H and -d, though we use h2load for
# that in practice). This file owns the gcannon ↔ driver interface.

# connections-1m: how many connections a server holds, grown a step at a time
# with gcannon's step ramp (>= 0.12.0: --ramp-p99 with --rate). From
# CONN_RAMP_START connections, CONN_RAMP_STEP more a step, up to the profile's
# million. --rate is the rate at the million, 250K req/s: every connection
# sends one request every four seconds, so a step of n connections offers n/4
# req/s. Four seconds stays inside the 5s keep-alive default of Node, uvicorn
# and actix: at five, actix's timeouts raced every request. Each step waits up
# to CONN_RAMP_WARMUP_MAX for its new connections, runs CONN_RAMP_SETTLE more
# seconds, then measures CONN_RAMP_WINDOW. The ramp stops
# at the first step that fails: connections not set up in time, closed by the
# server, errors, a request left unanswered, or a p99 over CONN_RAMP_P99 (1 s: the
# score's p99 term is already zero by ~120 ms, so the threshold only stops a
# server that stalls, and a garbage-collected runtime's pauses aren't one). A
# failing step is measured again, up to CONN_RAMP_TRIES windows, and passes if
# one does: a server that has just taken a step's connections may still be
# settling. The million always takes every window, and gcannon reports the best
# (lowest p99). scripts/conn_hold.py reports that window of the last step that
# passed: how many connections it held, and the server's CPU and memory over
# exactly that window. Over 127.0.0.1-.CONN1M_ADDRS (one source address holds
# ~64.5K connections to one destination), 31,250 to an address at the million.
# First connects are capped per thread, CONN1M_CONNECT_LIMIT, so a step's
# SYNs never land at once.
GCANNON_RATE_CONNECTIONS_1M="${GCANNON_RATE_CONNECTIONS_1M:-250000}"
CONN1M_ADDRS="${CONN1M_ADDRS:-32}"
CONN1M_CONNECT_LIMIT="${CONN1M_CONNECT_LIMIT:-64}"
CONN_RAMP_START="${CONN_RAMP_START:-1024}"
CONN_RAMP_STEP="${CONN_RAMP_STEP:-100000}"
CONN_RAMP_WINDOW="${CONN_RAMP_WINDOW:-10}"
CONN_RAMP_SETTLE="${CONN_RAMP_SETTLE:-5}"
CONN_RAMP_WARMUP_MAX="${CONN_RAMP_WARMUP_MAX:-60}"
CONN_RAMP_P99="${CONN_RAMP_P99:-1s}"
CONN_RAMP_TRIES="${CONN_RAMP_TRIES:-3}"

# uneven-con: the baseline GET in a closed loop, measured twice (gcannon >= 0.13.2,
# --skew). The load runs UNEVEN_SETTLE seconds once every connection is up, then
# UNEVEN_WINDOW with all of them busy. gcannon then reads which CPU answers each
# connection (SO_INCOMING_CPU, over loopback the CPU the server's thread sent
# from; --skew-cpus, the server's cpuset, leaves out readings that name one of
# gcannon's own CPUs), and all but UNEVEN_KEEP of the server's CPUs go quiet,
# with exactly UNEVEN_ACTIVE connections left busy, evenly over the CPUs kept:
# the same for every server. The quiet ones send nothing more and stay open.
# UNEVEN_SKEW_SETTLE later, the second window runs on the busy ones. scripts/window_cpu.py reads the server's CPU
# over each window at gcannon's marks. About 45 s in all, so the run gets a
# longer timeout than the 45 s every other gcannon run has.
UNEVEN_WINDOW="${UNEVEN_WINDOW:-10}"
UNEVEN_SETTLE="${UNEVEN_SETTLE:-5}"
UNEVEN_KEEP="${UNEVEN_KEEP:-2}"
UNEVEN_ACTIVE="${UNEVEN_ACTIVE:-1024}"
UNEVEN_CONNECT_LIMIT="${UNEVEN_CONNECT_LIMIT:-64}"
UNEVEN_WARMUP_MAX="${UNEVEN_WARMUP_MAX:-60}"
UNEVEN_SKEW_SETTLE="${UNEVEN_SKEW_SETTLE:-10}"

# json: the seed gcannon fills the placeholders from, so every run sends the
# same values; and how many answers scripts/json_checker.py must have checked,
# all of them right, for a run to count.
JSON_SEED="${JSON_SEED:-2026}"
JSON_CHECK_MIN="${JSON_CHECK_MIN:-20}"

# ── Build arguments ─────────────────────────────────────────────────────────

# Usage: gcannon_build_args <endpoint> <conns> <pipeline> <duration> [req_per_conn]
# Emits one token per line — caller captures with `mapfile -t gc_args`.
#
# req_per_conn is only honored for endpoints that don't hardcode their own -r.
# Today that's the empty (baseline/limited-conn), json and ws-echo
# (echo-ws-limited) cases.
gcannon_build_args() {
    local endpoint="$1" conns="$2" pipeline="$3" duration="$4" req_per_conn="${5:-0}"
    local -a args

    case "$endpoint" in
        "")  # default: baseline / limited-conn
            # Mixed GET / POST-Content-Length / POST-Transfer-Encoding:chunked
            # rotation, matching the "Mixed GET/POST with query parsing" README
            # description and validate.sh's three-shape correctness suite.
            args=("http://localhost:$PORT"
                  --raw "$REQUESTS_DIR/get.raw,$REQUESTS_DIR/post_cl.raw,$REQUESTS_DIR/post_chunked.raw"
                  -c "$conns" -t "$THREADS" -d "$duration" -p "$pipeline")
            [ "$req_per_conn" -gt 0 ] 2>/dev/null && args+=(-r "$req_per_conn")
            ;;
        async-db)
            args=("http://localhost:$PORT"
                  --raw "$REQUESTS_DIR/async-db-5.raw,$REQUESTS_DIR/async-db-10.raw,$REQUESTS_DIR/async-db-20.raw,$REQUESTS_DIR/async-db-35.raw,$REQUESTS_DIR/async-db-50.raw"
                  -c "$conns" -t "$THREADS" -d 10s -p "$pipeline" -r 25)
            ;;
        async)
            # One template, a flat wait. The value still travels in the path, so
            # the handler has to parse it out of the route -- what a constant
            # delay gives up is the on-the-wire variation, which is why
            # validate.sh draws its own values and asserts the differential.
            #
            # No -r: connections are held for the whole run. That is the point.
            # Every held connection is one request the server is currently
            # sleeping on, so 32K connections means 32K live timers.
            #
            # 10s rather than the 5s default: long enough that establishing the
            # connections is a small share of the window, short enough to keep
            # three runs plus their cool-downs reasonable.
            #
            # ASYNC_THREADS overrides the generator's thread count for this
            # profile alone. It exists because the result moves with it: on a
            # 32-core box, holding the server fixed and changing only this took
            # throughput from 1.42M at 8 threads to 2.16M at 16, so some of what
            # the profile reports is the generator rather than the server. The
            # default stays at THREADS so nothing changes unless it is set.
            args=("http://localhost:$PORT"
                  --raw "$REQUESTS_DIR/async-delay.raw"
                  -c "$conns" -t "${ASYNC_THREADS:-$THREADS}" -d 10s -p "$pipeline")
            ;;
        fortunes)
            # Single endpoint, fixed 12-row seed + 1 runtime-injected row.
            # No --raw rotation: every request is the same GET; the per-request
            # variance lives inside the handler (sort + render).
            args=("http://localhost:$PORT/fortunes"
                  -c "$conns" -t "$THREADS" -d "$duration" -p "$pipeline")
            ;;
        json)
            # POST /json?k=<k> with the corpus's 4096 requests in requests/json/
            # (scripts/json_bodies.py writes them before the run: gcannon_run).
            # gcannon moves a connection to the next request each time it
            # reconnects, so with -r (the profile's 25) the connections walk
            # the whole corpus between them. Every request's k and every
            # record's id are placeholders, a random 9-digit number each time
            # (gcannon >= 0.15.0), from a fixed seed: the same values, the
            # same work, every run. Each run is PROFILE_DURATION long.
            args=("http://localhost:$PORT"
                  --raw-dir "$REQUESTS_DIR/json" --seed "$JSON_SEED"
                  -c "$conns" -t "$THREADS" -d "$duration" -p "$pipeline" -r "$req_per_conn")
            ;;
        json-compressed)
            args=("http://localhost:$PORT"
                  --raw "$REQUESTS_DIR/json-gzip-25.raw,$REQUESTS_DIR/json-gzip-40.raw,$REQUESTS_DIR/json-gzip-50.raw"
                  -c "$conns" -t "$THREADS" -d "$duration" -p "$pipeline" -r 25)
            ;;
        ws-echo)
            args=("http://localhost:$PORT/ws" --ws
                  -c "$conns" -t "$THREADS" -d "$duration" -p "$pipeline")
            # echo-ws-limited passes req_per_conn: gcannon's quota check sits
            # above its ws/http branch, so -r caps frames per connection and
            # retires the socket once drained. Each replacement connection
            # redoes the HTTP/1.1 upgrade, which is what that profile measures.
            [ "$req_per_conn" -gt 0 ] 2>/dev/null && args+=(-r "$req_per_conn")
            ;;
        uneven-con)
            # One request, the baseline GET (as CON-1M's). A connection keeps its
            # request for life, so with baseline's three the connections left
            # busy after the skew could carry another mix than the first
            # window's. 64,000 connections, the most one source address holds to
            # one port here (see async in profiles.sh): each of the server's CPUs
            # holds about 1,000, so the two kept have twice the 512 each that
            # stay busy. Their first connects are paced, --connect-limit per
            # thread, so that no listen backlog overflows.
            args=("http://127.0.0.1:$PORT/baseline11?a=1&b=2"
                  -c "$conns" -t "$THREADS" -d "${UNEVEN_WINDOW}s" -p "$pipeline"
                  --connect-limit "$UNEVEN_CONNECT_LIMIT" --warmup-max "${UNEVEN_WARMUP_MAX}s"
                  --settle "${UNEVEN_SETTLE}s" --skew-keep "$UNEVEN_KEEP" --skew-active "$UNEVEN_ACTIVE"
                  --skew-settle "${UNEVEN_SKEW_SETTLE}s" --json)
            # The server's CPUs, when it was given them: the profile's cpuset,
            # unless this box is too small for it (framework_start then gives
            # the server every CPU, as it does here)
            local top
            top=$(grep -oE '[0-9]+' <<< "${PROF_CPU:-}" | sort -n | tail -1)
            if [[ "${PROF_CPU:-}" == *[-,]* ]] && [ -n "$top" ] && [ "$top" -lt "$(nproc)" ]; then
                args+=(--skew-cpus "$PROF_CPU")
            fi
            ;;
        connections-1m)
            # The baseline GET: what varies here is how many connections are
            # held, so the request stays the one subscribers are already
            # validated on. gcannon_run hands the --args-- part to
            # scripts/conn_hold.py, which owns everything around the load.
            # -c is the ceiling and -d each step's window.
            local url="http://127.0.0.1:$PORT/baseline11?a=1&b=2"
            args=(--hold-- "$endpoint" "$conns" "$GCANNON_RATE_CONNECTIONS_1M" "$PORT"
                  "$CONN_RAMP_WARMUP_MAX" "$CONN1M_ADDRS"
                  --args-- "$url"
                  -c "$conns" -t "$THREADS" -d "${CONN_RAMP_WINDOW}s"
                  --ramp "$CONN_RAMP_START" --ramp-step "+$CONN_RAMP_STEP" --ramp-p99 "$CONN_RAMP_P99"
                  --ramp-tries "$CONN_RAMP_TRIES"
                  --rate "$GCANNON_RATE_CONNECTIONS_1M" --addr-span "$CONN1M_ADDRS"
                  --connect-limit "$CONN1M_CONNECT_LIMIT"
                  --warmup-max "${CONN_RAMP_WARMUP_MAX}s" --settle "${CONN_RAMP_SETTLE}s" --json)
            ;;
        *)
            fail "gcannon_build_args: unknown endpoint '$endpoint'"
            ;;
    esac

    printf '%s\n' "${args[@]}"
}

# ── Execute ─────────────────────────────────────────────────────────────────

# Run gcannon with the given args, return output on stdout.
# Honors GCANNON_MODE=native|docker.
gcannon_run() {
    if [ "${1:-}" = "--hold--" ]; then
        _gcannon_hold_run "${@:2}"
        return 0
    fi
    local -a args=("$@")
    # json: the corpus has to be there, and the one the profile measures
    # (scripts/json_bodies.py checks its fingerprint), and gcannon runs under
    # scripts/json_checker.py, which checks answers while the load runs. The
    # checker sits on gcannon's CPUs, away from the server's.
    local -a check=()
    if [[ -n "${REQUESTS_DIR:-}" && " ${args[*]} " == *" --raw-dir $REQUESTS_DIR/json "* ]]; then
        if ! taskset -c "$GCANNON_CPUS" python3 "$SCRIPT_DIR/json_bodies.py" --ensure "$REQUESTS_DIR/json" >&2; then
            echo "JSONCHECK {\"checked\": 0, \"wrong\": 0, \"errors\": 0, \"first_error\": \"the json corpus could not be written\"}"
            return 0
        fi
        check=(taskset -c "$GCANNON_CPUS" python3 "$SCRIPT_DIR/json_checker.py"
               --corpus "$REQUESTS_DIR/json" --port "$PORT" --)
    fi
    # --skew (uneven-con) measures two windows with a wait between them, and
    # scripts/window_cpu.py reads the server's CPU over each at gcannon's marks
    local limit=45
    local -a wrap=()
    if [[ " ${args[*]} " == *" --skew "* || " ${args[*]} " == *" --skew-keep "* ]]; then
        limit=$(( UNEVEN_WARMUP_MAX + UNEVEN_SETTLE + 2 * UNEVEN_WINDOW + UNEVEN_SKEW_SETTLE + 60 ))
        local cpu_stat=""
        [ -n "${CONTAINER_NAME:-}" ] && cpu_stat=$(_cgroup_cpu_path "$CONTAINER_NAME" 2>/dev/null)
        [ -n "$cpu_stat" ] && wrap=(python3 "$SCRIPT_DIR/window_cpu.py" --cpu-stat "$cpu_stat" --)
    fi
    if [ "$GCANNON_MODE" = "native" ]; then
        timeout "$limit" "${wrap[@]}" "${check[@]}" taskset -c "$GCANNON_CPUS" \
            env LD_LIBRARY_PATH=/usr/lib "$GCANNON" "${args[@]}" 2>&1 || true
    else
        timeout "$limit" "${wrap[@]}" "${check[@]}" docker run --rm --init --network host \
            --cpuset-cpus="$GCANNON_CPUS" \
            --security-opt seccomp=unconfined \
            --ulimit memlock=-1:-1 --ulimit nofile=1048576:1048576 \
            -v "$REQUESTS_DIR:$REQUESTS_DIR:ro" \
            "$GCANNON_IMAGE" "${args[@]}" 2>&1 || true
    fi
}

# The held-connection profile: gcannon under scripts/conn_hold.py,
# which probes the listener, refuses a run the host cannot hold, raises the
# open-file limit for the fleet, and reads the server cgroup's CPU at
# gcannon's window markers. stdout is the wrapper's JSON summary; stderr
# (gcannon's own lines) goes straight to the log.
_gcannon_hold_run() {
    local profile="$1" conns="$2" rate="$3" hport="$4" warm="$5" addrs="$6"
    shift 6
    [ "${1:-}" = "--args--" ] && shift
    local nofile mem
    read -r nofile mem <<< "$(held_conn_limits)"
    local -a prefix
    if [ "$GCANNON_MODE" = "native" ]; then
        prefix=(taskset -c "$GCANNON_CPUS" env LD_LIBRARY_PATH=/usr/lib "$GCANNON")
    else
        prefix=(docker run --rm --network host --cpuset-cpus="$GCANNON_CPUS"
                --security-opt seccomp=unconfined
                --ulimit memlock=-1:-1 --ulimit nofile="$nofile:$nofile"
                -v "$REQUESTS_DIR:$REQUESTS_DIR:ro" "$GCANNON_IMAGE")
    fi
    local cpu_stat=""
    if [ -n "${CONTAINER_NAME:-}" ]; then
        cpu_stat=$(_cgroup_cpu_path "$CONTAINER_NAME" 2>/dev/null) || cpu_stat=""
    fi
    # Kernel memory per connection: both sockets and a conntrack entry.
    local kernel_kib=8
    # The whole run's ceiling: the step ramp's every step at its slowest.
    local steps=$(( (conns - CONN_RAMP_START + CONN_RAMP_STEP - 1) / CONN_RAMP_STEP + 1 ))
    local limit=$(( steps * (warm + CONN_RAMP_SETTLE + CONN_RAMP_TRIES * CONN_RAMP_WINDOW) + 300 ))
    timeout "$limit" python3 "$SCRIPT_DIR/conn_hold.py" \
        --profile "$profile" --conns "$conns" --rate "$rate" --port "$hport" \
        --probe "127.0.0.2,127.0.0.$addrs" --span "127.0.0.1-127.0.0.$addrs" \
        ${cpu_stat:+--cpu-stat "$cpu_stat"} --server-mem "${FRAMEWORK_MEM_LIMIT:-$mem}" \
        --kib-per-conn 4 --kernel-kib-per-conn "$kernel_kib" \
        -- "${prefix[@]}" --args-- "$@" || true
}

# ── Parse output ────────────────────────────────────────────────────────────

# The held-connection profile: the fixed-rate keys benchmark.sh reads (the same ones
# zrk_parse emits for the latency profiles), from conn_hold.py's summary, and how far
# the ramp got and the server's memory at that step.
_gcannon_hold_parse() {
    python3 - "$1" <<'PY'
import json, sys
raw = sys.argv[1]
s, e = raw.find("{"), raw.rfind("}")
try:
    d = json.loads(raw[s:e + 1]) if s >= 0 and e > s else {}
except ValueError:
    d = {}
if not d:
    sys.stderr.write("[gcannon] no held-connection summary in the output:\n%s\n" % (raw[:2000] or "<empty>"))
lat = d.get("latency_us") or {}
codes = d.get("status_codes") or {}
print("rps=%d" % round(d.get("rps") or 0))
print("avg_lat=%.1fus" % (lat.get("mean") or 0))
# The median, which the held-connection score weighs (latency_score.HELD).
print("p50_lat=%.1fus" % (lat.get("p50") or 0))
print("p99_lat=%.1fus" % (lat.get("p99") or 0))
print("p999_lat=%.1fus" % (lat.get("p99_9") or 0))
print("reconnects=%d" % (d.get("reconnects") or 0))
print("bandwidth=%.2fMB/s" % ((d.get("bytes_per_sec") or 0) / 1e6))
for k in ("2xx", "3xx", "4xx", "5xx"):
    print("status_%s=%d" % (k, codes.get(k) or 0))
print("rate_ratio=%.4f" % (d.get("rate_ratio") or 0))
print("duration=%.0fs" % (d.get("duration_s") or 0))
print("target_rate=%d" % (d.get("target_rate") or 0))
print("max_schedule_lag_us=%d" % (d.get("max_schedule_lag_us") or 0))
if d.get("connections_open") is not None:
    print("connections_open=%d" % d["connections_open"])
if d.get("connections_reached") is not None:
    print("connections_reached=%d" % d["connections_reached"])
    print("ramp_stopped=%s" % (d.get("ramp_stopped") or "unknown"))
if d.get("server_mem_kib") is not None:
    print("server_mem_mib=%.1f" % (d["server_mem_kib"] / 1024.0))
print("connect_errors=%d" % ((d.get("errors") or {}).get("connect") or 0))
if d.get("server_cpu_usec") is not None:
    print("cpu_usec_window=%d" % d["server_cpu_usec"])
if d.get("hold_error"):
    print("hold_error=%s" % " ".join(str(d["hold_error"]).split()))
PY
}

# uneven-con: gcannon's --json report, whose figures are the second window's (the
# one with all but two of the server's CPUs quiet), and its skew block: the first
# window's rate, the ratio of the two, and what went quiet. With window_cpu.py's
# server_cpu, the server's CPU over each window: the second's replaces the
# whole run's sampled average (cpu_pct_window, cpu_usec_window). Fails without
# the skew block, which is what a gcannon older than 0.13.0 leaves out.
_gcannon_skew_parse() {
    python3 - "$1" <<'PY'
import json, sys
raw = sys.argv[1]
s, e = raw.find("{"), raw.rfind("}")
try:
    d = json.loads(raw[s:e + 1]) if s >= 0 and e > s else {}
except ValueError:
    d = {}
k = d.get("skew")
if not k:
    lines = [l for l in raw.splitlines() if l.strip()]
    sys.stderr.write("[gcannon] no skew report in the output (uneven-con needs gcannon >= 0.13.2): %s\n"
                     % (lines[0][:300] if lines else "<empty>"))
    sys.exit(1)
lat = d.get("latency_us") or {}
st = d.get("status") or {}
# gcannon's rps counts every answer; this one the 2xx alone (MIN_2XX_SHARE,
# scripts/lib/common.sh), times their share. The first window's even_rps has no
# status classes to take them from.
answered = d.get("responses") or 0
print("rps=%d" % round((d.get("rps") or 0) * ((st.get("2xx") or 0) / answered if answered else 0)))
print("avg_lat=%.1fus" % (lat.get("avg") or 0))
print("p50_lat=%.1fus" % (lat.get("p50") or 0))
print("p99_lat=%.1fus" % (lat.get("p99") or 0))
print("p999_lat=%.1fus" % (lat.get("p999") or 0))
print("reconnects=%d" % (d.get("reconnects") or 0))
print("bandwidth=%.2fMB/s" % ((d.get("bandwidth_bps") or 0) / 1e6))
for c in ("2xx", "3xx", "4xx", "5xx"):
    print("status_%s=%d" % (c, st.get(c) or 0))
print("duration=%.0fs" % (d.get("elapsed_sec") or 0))
even = k.get("even") or {}
print("even_rps=%d" % round(even.get("rps") or 0))
print("even_p99_lat=%.1fus" % (even.get("p99_us") or 0))
print("skew_ratio=%.4f" % (k.get("ratio") or 0))
print("skew_cpus=%d" % (k.get("cpus") or 0))
print("skew_cpus_quiet=%d" % (k.get("cpus_quiet") or 0))
print("skew_connections_quiet=%d" % (k.get("connections_quiet") or 0))
print("skew_connections_unplaced=%d" % (k.get("connections_unplaced") or 0))
print("skew_agreement=%.4f" % (k.get("agreement") or 0))
print("skew_quiet_closed=%d" % (k.get("quiet_closed_by_server") or 0))
print("skew_busy_closed=%d" % (k.get("busy_closed_by_server") or 0))
cpu = d.get("server_cpu") or {}
sk, ev = cpu.get("skewed"), cpu.get("even")
if sk and sk.get("sec"):
    print("cpu_usec_window=%d" % sk["usec"])
    print("cpu_pct_window=%.1f" % (100.0 * sk["usec"] / (sk["sec"] * 1e6)))
if ev and ev.get("sec"):
    print("even_cpu_pct=%.1f" % (100.0 * ev["usec"] / (ev["sec"] * 1e6)))
    answered = (even.get("rps") or 0) * (even.get("sec") or 0)
    if answered > 0:
        print("even_cpu_per_req_us=%.2f" % (ev["usec"] / answered))
PY
}

# Usage: gcannon_parse <endpoint> <output>
# Echoes KEY=VALUE lines. Caller reads into an assoc array.
# json: the verdict of scripts/json_checker.py, the last line of the output. A
# run counts only if the checker read at least JSON_CHECK_MIN answers while
# the load ran and every one was right.
_gcannon_json_check() {
    python3 - "$1" "$JSON_CHECK_MIN" <<'PY'
import json, sys
raw, least = sys.argv[1], int(sys.argv[2])
line = next((l for l in reversed(raw.splitlines()) if l.startswith("JSONCHECK ")), None)
if line is None:
    sys.stderr.write("[json] no verdict from scripts/json_checker.py in the output\n")
    sys.exit(1)
v = json.loads(line[len("JSONCHECK "):])
if v.get("wrong"):
    sys.stderr.write("[json] %d of %d answers checked during the run were wrong, first: %s\n"
                     % (v["wrong"], v["checked"], v.get("first_wrong")))
    sys.exit(1)
if v.get("checked", 0) < least:
    hint = " (json needs gcannon >= 0.15.0: --raw-dir, --seed)" if "Usage: gcannon" in raw else ""
    sys.stderr.write("[json] only %d answers checked during the run, fewer than %d: %s%s\n"
                     % (v.get("checked", 0), least, v.get("first_error"), hint))
    sys.exit(1)
sys.stderr.write("[json] %d answers checked during the run, every one right\n" % v["checked"])
PY
}

gcannon_parse() {
    local endpoint="$1" output="$2"

    if [ "$endpoint" = "json" ]; then
        _gcannon_json_check "$output" || return 1
    fi

    case "$endpoint" in
        connections-1m)
            _gcannon_hold_parse "$output"
            return 0
            ;;
        uneven-con)
            _gcannon_skew_parse "$output"
            return $?
            ;;
    esac

    # rps — compute from 2xx (or 3xx for caching, or WS frames for ws-echo)
    # divided by the actual measured duration.
    #
    # grep + head don't fail on empty input, so their fallbacks never fire —
    # the `:-` default on the variable itself is what guarantees a number.
    #
    # The "summary" line is the single source of truth across gcannon
    # versions and modes. Its shape is one of:
    #
    #   <req>  requests     in <dur>s, <resp>  responses       (plain http)
    #   <req>  frames sent  in <dur>s, <resp>  frames received (--ws, new gcannon)
    #
    # We pull <dur> from the middle field and <resp> (the *second* number on
    # the line) from the tail. For ws-echo we use <resp> directly as the
    # received-frame count; for everything else we take 2xx/3xx as before.
    local duration_secs ok
    duration_secs=$(echo "$output" | grep -oP '(?:requests|frames sent) in \K[\d.]+' | head -1)
    duration_secs=${duration_secs:-1}

    case "$endpoint" in
        caching)
            ok=$(echo "$output" | grep -oP '3xx=\K\d+' | head -1)
            ;;
        ws-echo)
            # Prefer the "N (responses|frames received)" tail of the summary
            # line — present in every gcannon version. Fall back to the
            # explicit "WS frames:" / "2xx=" counters if that regex misses.
            ok=$(echo "$output" | grep -oP '\d+\s+(?:responses|frames received)' | head -1 | grep -oP '\d+')
            [ -z "$ok" ] && ok=$(echo "$output" | grep -oP 'WS frames:\s*\K\d+' | head -1)
            [ -z "$ok" ] && ok=$(echo "$output" | grep -oP '2xx=\K\d+' | head -1)
            ;;
        *)
            ok=$(echo "$output" | grep -oP '2xx=\K\d+' | head -1)
            ;;
    esac
    ok=${ok:-0}

    echo "rps=$(awk -v ok="$ok" -v dur="$duration_secs" \
        'BEGIN { if (dur+0 > 0) printf "%d", ok/dur; else print 0 }' 2>/dev/null || echo 0)"
    echo "avg_lat=$(echo "$output" | grep "Latency" | head -1 | awk '{print $2}')"
    echo "p99_lat=$(echo "$output" | grep "Latency" | head -1 | awk '{print $5}')"
    echo "reconnects=$(echo "$output" | grep -oP 'Reconnects: \K\d+' | head -1 || echo 0)"
    echo "bandwidth=$(echo "$output" | grep -oP 'Bandwidth:\s+\K\S+' | head -1 || echo 0)"

    if [ "$endpoint" = "ws-echo" ]; then
        # Reuse the same "responses|frames received" fallback cascade used
        # above for the rps computation.
        local ws_total
        ws_total=$(echo "$output" | grep -oP '\d+\s+(?:responses|frames received)' | head -1 | grep -oP '\d+')
        [ -z "$ws_total" ] && ws_total=$(echo "$output" | grep -oP 'WS frames:\s*\K\d+' | head -1)
        [ -z "$ws_total" ] && ws_total=$(echo "$output" | grep -oP '2xx=\K\d+' | head -1)
        echo "status_2xx=${ws_total:-0}"
        echo "status_3xx=0"; echo "status_4xx=0"; echo "status_5xx=0"
    else
        echo "status_2xx=$(echo "$output" | grep -oP '2xx=\K\d+' | head -1 || echo 0)"
        echo "status_3xx=$(echo "$output" | grep -oP '3xx=\K\d+' | head -1 || echo 0)"
        echo "status_4xx=$(echo "$output" | grep -oP '4xx=\K\d+' | head -1 || echo 0)"
        echo "status_5xx=$(echo "$output" | grep -oP '5xx=\K\d+' | head -1 || echo 0)"
    fi
}
