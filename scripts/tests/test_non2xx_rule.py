"""One rule for answers that are not 2xx, whatever the load generator.

rps counts the 2xx answers alone, and run_one() in benchmark.sh drops a run whose answers are
less than MIN_2XX_SHARE 2xx (scripts/lib/common.sh). The adapters in scripts/lib/tools/ only
report what their generator counted: the December Hackathon's harness calls gcannon_parse on
runs where a quarter of the answers are 4xx by design.

The outputs below are the generators' own, from short runs against a server answering every
twentieth request with a 503 (wrk 4.2.0, zrk 2.3.0, h2load 1.59.0 in HTTP/1.1 mode, gcannon).
"""

import json
import os
import pathlib
import re
import subprocess
import tempfile
import unittest

from test_uneven_con import REPORT as UNEVEN_REPORT


ROOT = pathlib.Path(__file__).resolve().parents[2]
TOOLS = ROOT / "scripts/lib/tools"

WRK = """Running 3s test @ http://127.0.0.1:18947/
  2 threads and 16 connections
  Thread Stats   Avg      Stdev     Max   +/- Stdev
    Latency    81.87us    3.66us 411.00us   97.03%
    Req/Sec    97.75k   802.04    99.17k    75.81%
  Latency Distribution
     50%   82.00us
     75%   82.00us
     90%   84.00us
     99%   88.00us
  602814 requests in 3.10s, 38.49MB read
  Non-2xx or 3xx responses: 30140
Requests/sec: 194494.34
Transfer/sec:     12.42MB
"""

ZRK = {
    "zrk_version": "2.3.0",
    "duration_s": 3.0, "requests": 11999, "bytes": 803334,
    "achieved_rate": 3999.55, "target_rate": 4000, "target_rate_end": 4000, "rate_ratio": 0.9999,
    "bytes_per_sec": 267769.94, "error_rate": 0.050004, "max_schedule_lag_us": 0,
    "latency_us": {"min": 13, "mean": 63.6, "stdev": 10.1, "max": 335, "p50": 62, "p75": 63,
                   "p90": 65, "p99": 106, "p99_9": 170, "p99_99": 293},
    "status_codes": {"1xx": 0, "2xx": 11399, "3xx": 0, "4xx": 0, "5xx": 600},
    "errors": {"connect": 0, "read": 0, "write": 0, "timeout": 0, "deadline": 0, "non_2xx_3xx": 600},
}

H2LOAD = """finished in 3.00s, 182016.33 req/s, 11.62MB/s
requests: 546049 total, 546065 started, 546049 done, 518747 succeeded, 27302 failed, 0 errored, 0 timeout
status codes: 518747 2xx, 0 3xx, 0 4xx, 27302 5xx
traffic: 34.86MB (36557972) total, 19.27MB (20203998) headers (space savings 0.00%), 1.09MB (1146714) data
                     min         max         mean         sd        +/- sd
time for request:       42us       502us        87us        22us    96.46%
"""

GCANNON = """
  Thread Stats   Avg      p50      p90      p99    p99.9
    Latency     82us     82us     85us     92us    110us

  576527 requests in 3.00s, 576527 responses
  Throughput: 192.16K req/s
  Bandwidth:  12.27MB/s
  Status codes: 2xx=547700, 3xx=0, 4xx=0, 5xx=28827
  Latency samples: 576527 / 576527 responses (100.0%)

  WARNING: 28827/576527 responses (5.0%) had unexpected status (expected 2xx)
"""


def zrk_json(ok, bad):
    d = json.loads(json.dumps(ZRK))
    d["status_codes"].update({"2xx": ok, "5xx": bad})
    return json.dumps(d, indent=2)


def keys(stdout):
    return dict(line.split("=", 1) for line in stdout.splitlines() if "=" in line)


def adapter(script, *files, **env):
    """bash with common.sh and the given tool files sourced, then `script`."""
    sources = "".join(f'source "{TOOLS / f}"\n' for f in files)
    return subprocess.run(
        ["bash", "-c", f'set -euo pipefail\nsource "{ROOT}/scripts/lib/common.sh"\n{sources}{script}'],
        env={**os.environ, **env}, capture_output=True, text=True, check=False)


class RuleTests(unittest.TestCase):
    def check(self, counts, **env):
        return adapter("meets_2xx_share " + " ".join(map(str, counts)), **env)

    def test_a_tenth_of_a_percent_is_allowed(self):
        self.assertEqual(self.check([999, 0, 0, 1]).returncode, 0)
        self.assertEqual(self.check([9990, 5, 3, 2]).returncode, 0)

    def test_more_is_not_and_says_so(self):
        r = self.check([998, 0, 1, 1])
        self.assertEqual(r.returncode, 1)
        self.assertIn("2 of 1000 answers were not 2xx (3xx 0, 4xx 1, 5xx 1), 0.200%", r.stdout)
        self.assertIn("0.100% a run may have", r.stdout)
        self.assertEqual(self.check([9989, 5, 3, 3]).returncode, 1)

    def test_a_run_with_no_answers_is_not_this_rules_to_judge(self):
        self.assertEqual(self.check([0, 0, 0, 0]).returncode, 0)

    def test_every_answer_wrong_is_rejected(self):
        self.assertEqual(self.check([0, 0, 0, 5]).returncode, 1)

    def test_at_one_any_answer_that_is_not_2xx_rejects(self):
        self.assertEqual(self.check([5723638, 0, 112, 0], MIN_2XX_SHARE="1").returncode, 1)
        self.assertEqual(self.check([1000, 1, 0, 0], MIN_2XX_SHARE="1").returncode, 1)
        self.assertEqual(self.check([1000, 0, 0, 0], MIN_2XX_SHARE="1").returncode, 0)

    def test_the_threshold_is_set_in_one_place(self):
        scripts = [*(ROOT / "scripts").rglob("*.sh"), *(ROOT / "scripts").rglob("*.py")]
        assigned = [p for p in scripts
                    if re.search(r"^\s*MIN_2XX_SHARE\s*=", p.read_text(errors="replace"), re.MULTILINE)]
        self.assertEqual(assigned, [ROOT / "scripts/lib/common.sh"])

    def test_the_harness_judges_and_the_adapters_only_report(self):
        run_one = re.search(r"^run_one\(\) \{\n.*?^\}", (ROOT / "scripts/benchmark.sh").read_text(),
                            re.MULTILINE | re.DOTALL)[0]
        self.assertIn("meets_2xx_share", run_one)
        for tool in [*TOOLS.glob("*.sh"), *TOOLS.glob("*.py")]:
            self.assertNotIn("meets_2xx_share", tool.read_text(), tool.name)


class AdapterTests(unittest.TestCase):
    def test_wrk_takes_its_non2xx_count_out_of_rps(self):
        r = adapter('wrk_parse json-tls "$OUT"', "wrk.sh", OUT=WRK)
        self.assertEqual(r.returncode, 0, r.stderr)
        k = keys(r.stdout)
        # Requests/sec times the 2xx share: 572674 answers over the measured 3.0994 s
        self.assertEqual(k["rps"], "184769")
        self.assertEqual((k["status_2xx"], k["status_3xx"], k["status_4xx"], k["status_5xx"]),
                         ("572674", "0", "0", "30140"))
        self.assertEqual(set(k), {"rps", "avg_lat", "p99_lat", "reconnects", "bandwidth",
                                  "status_2xx", "status_3xx", "status_4xx", "status_5xx"})

    def test_wrk_without_errors_keeps_its_own_rate(self):
        clean = WRK.replace("  Non-2xx or 3xx responses: 30140\n", "")
        k = keys(adapter('wrk_parse static-tls "$OUT"', "wrk.sh", OUT=clean).stdout)
        self.assertEqual((k["rps"], k["status_2xx"], k["status_5xx"]), ("194494", "602814", "0"))

    def test_zrk_rate_and_rate_ratio_count_2xx_answers(self):
        r = adapter('zrk_parse latency-1m "$OUT"', "zrk.sh", OUT=json.dumps(ZRK))
        self.assertEqual(r.returncode, 0, r.stderr)
        k = keys(r.stdout)
        # zrk's achieved_rate (3999.55) and rate_ratio count the 600 503s as well
        self.assertEqual(k["rps"], "3800")
        self.assertEqual(k["rate_ratio"], "0.9499")
        self.assertEqual((k["status_2xx"], k["status_5xx"]), ("11399", "600"))
        self.assertEqual(set(k), {"rps", "avg_lat", "p50_lat", "p99_lat", "p999_lat", "reconnects",
                                  "bandwidth", "status_2xx", "status_3xx", "status_4xx", "status_5xx",
                                  "rate_ratio", "duration", "target_rate", "max_schedule_lag_us"})

    def test_zrk_without_errors_keeps_its_own_rate(self):
        k = keys(adapter('zrk_parse 8gbit "$OUT"', "zrk.sh", OUT=zrk_json(11999, 0)).stdout)
        self.assertEqual((k["rps"], k["rate_ratio"]), ("4000", "0.9999"))

    def test_h2load_reports_answers_that_are_not_2xx(self):
        r = adapter('h2load_parse h2 "$OUT"', "h2load.sh", OUT=H2LOAD)
        self.assertEqual(r.returncode, 0, r.stderr)
        k = keys(r.stdout)
        self.assertEqual(k["rps"], "172915")
        self.assertEqual((k["status_2xx"], k["status_5xx"]), ("518747", "27302"))
        self.assertEqual(set(k), {"rps", "duration", "avg_lat", "p99_lat", "max_lat", "reconnects",
                                  "bandwidth", "status_2xx", "status_3xx", "status_4xx", "status_5xx"})

    def test_h2load_rps_leaves_the_3xx_out(self):
        out = ("finished in 5.00s, 20.00 req/s, 2.00KB/s\n"
               "requests: 100 total, 100 started, 100 done, 100 succeeded, 0 failed, 0 errored, 0 timeout\n"
               "status codes: 90 2xx, 10 3xx, 0 4xx, 0 5xx\n")
        k = keys(adapter('h2load_parse h2 "$OUT"', "h2load.sh", OUT=out).stdout)
        self.assertEqual((k["rps"], k["status_3xx"]), ("18", "10"))

    def test_h2load_failures_without_a_status_class_are_5xx(self):
        # failed, not errored: answered, with a status h2load files in no class
        out = ("finished in 5.00s, 20.00 req/s, 2.00KB/s\n"
               "requests: 100 total, 100 started, 100 done, 99 succeeded, 1 failed, 0 errored, 0 timeout\n"
               "status codes: 99 2xx, 0 3xx, 0 4xx, 0 5xx\n")
        k = keys(adapter('h2load_parse h2 "$OUT"', "h2load.sh", OUT=out).stdout)
        self.assertEqual((k["status_2xx"], k["status_5xx"]), ("99", "1"))

    def test_h2load_streams_that_broke_off_still_reject_the_run(self):
        broken = H2LOAD.replace("27302 failed, 0 errored", "27302 failed, 3 errored")
        r = adapter('h2load_parse h2 "$OUT"', "h2load.sh", OUT=broken)
        self.assertNotEqual(r.returncode, 0)
        self.assertNotIn("rps=", r.stdout)

    def test_gcannon_parse_reports_4xx_without_failing(self):
        # what the December Hackathon's harness reads: a quarter of its answers are 4xx
        out = GCANNON.replace("2xx=547700, 3xx=0, 4xx=0, 5xx=28827", "2xx=432395, 3xx=0, 4xx=144132, 5xx=0")
        r = adapter('gcannon_parse htcpcp "$OUT"', "gcannon.sh", OUT=out)
        self.assertEqual(r.returncode, 0, r.stderr)
        k = keys(r.stdout)
        self.assertEqual((k["status_2xx"], k["status_4xx"]), ("432395", "144132"))
        self.assertEqual(k["rps"], str(int(432395 / 3.00)))

    def test_gcannon_rps_counts_2xx(self):
        k = keys(adapter('gcannon_parse "" "$OUT"', "gcannon.sh", OUT=GCANNON).stdout)
        self.assertEqual((k["rps"], k["status_5xx"]), ("182566", "28827"))

    def test_uneven_con_rps_counts_2xx(self):
        d = json.loads(UNEVEN_REPORT)
        d["status"].update({"2xx": 4019784 - 4020, "5xx": 4020})
        r = adapter('gcannon_parse uneven-con "$OUT"', "gcannon.sh", OUT=json.dumps(d))
        self.assertEqual(r.returncode, 0, r.stderr)
        k = keys(r.stdout)
        # gcannon's rps, 1339813.53, counts the 4020 503s
        self.assertEqual(k["rps"], "1338474")
        self.assertEqual(k["status_5xx"], "4020")


HARNESS = r'''
set -euo pipefail
source "$1/scripts/lib/common.sh"
source "$1/scripts/lib/tools/$TOOL.sh"
parse_profile() { PROF_ENDPOINT="$ENDPOINT"; PROF_PIPELINE=1; PROF_CPU=1; PROF_REQ=0; }
endpoint_tool() { echo "$TOOL"; }
held_conn_profile() { return 1; }
banner() { :; }
info() { echo "$*"; }
warn() { echo "$*" >&2; }
framework_start() { :; }
framework_wait_ready() { return 0; }
framework_stop() { echo STOPPED; }
stats_start() { :; }
stats_stop() { :; }
cpu_acct_start() { :; }
cpu_acct_stop() { CPU_ACCT_USEC=1000000; }
sleep() { :; }
h2load_check_version() { return 0; }
h2load_build_args() { echo ignored; }
zrk_build_args() { echo ignored; }
h2load_run() { printf '%s\n' "$LOAD_OUTPUT"; }
zrk_run() { printf '%s\n' "$LOAD_OUTPUT"; }
save_result() { echo "SAVED rps=$3 rate_ratio=${7:-}"; }
dump_benchmark_logs() { echo LOGS; }
save_benchmark_logs() { :; }
FRAMEWORK=sample
CONTAINER_NAME=sample
RUNS=1
DURATION=5s
SAVE_RESULTS=true
STATS_AVG_CPU=1%
STATS_PEAK_MEM=1MiB
STATS_BREAKDOWN=""
declare -A PROFILES=([baseline-h2]=ignored [latency-1m]=ignored)
declare -A PROFILE_DURATION=() PROFILE_WARMUP=()
declare -A BEST_M
'''


class HarnessTests(unittest.TestCase):
    """run_one() with the real rule and the real adapters; the generator and server stubbed."""

    def run_one(self, profile, tool, output, **env):
        run_one = re.search(r"^run_one\(\) \{\n.*?^\}", (ROOT / "scripts/benchmark.sh").read_text(),
                            re.MULTILINE | re.DOTALL)[0]
        with tempfile.TemporaryDirectory() as tmp:
            return subprocess.run(
                ["bash", "-c", HARNESS + run_one + f"\nrun_one {profile} 256 && exit 0 || exit $?\n",
                 "test", str(ROOT)],
                env={**os.environ, "TOOL": tool, "ENDPOINT": profile, "LOAD_OUTPUT": output,
                     "TMPDIR": tmp, **env},
                capture_output=True, text=True, check=False)

    def test_a_run_with_too_many_errors_is_not_saved(self):
        r = self.run_one("baseline-h2", "h2load", H2LOAD)
        self.assertNotEqual(r.returncode, 0, r.stdout)
        self.assertIn("run 1 failed: 27302 of 546049 answers were not 2xx", r.stderr)
        self.assertNotIn("SAVED", r.stdout)
        self.assertIn("LOGS", r.stdout)
        self.assertIn("STOPPED", r.stdout)

    def test_a_run_within_the_share_is_saved_on_its_2xx(self):
        out = (H2LOAD.replace("546049 done, 518747 succeeded, 27302 failed", "546049 done, 545999 succeeded, 50 failed")
                     .replace("518747 2xx, 0 3xx, 0 4xx, 27302 5xx", "545999 2xx, 0 3xx, 0 4xx, 50 5xx"))
        r = self.run_one("baseline-h2", "h2load", out)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(f"SAVED rps={int(545999 / 3)}", r.stdout)

    def test_at_one_the_same_run_is_not_saved(self):
        out = (H2LOAD.replace("546049 done, 518747 succeeded, 27302 failed", "546049 done, 545999 succeeded, 50 failed")
                     .replace("518747 2xx, 0 3xx, 0 4xx, 27302 5xx", "545999 2xx, 0 3xx, 0 4xx, 50 5xx"))
        r = self.run_one("baseline-h2", "h2load", out, MIN_2XX_SHARE="1")
        self.assertNotEqual(r.returncode, 0, r.stdout)
        self.assertNotIn("SAVED", r.stdout)

    def test_a_fixed_rate_run_is_rated_on_its_2xx(self):
        # 5 of 11,999 answers 503 (0.04%): the run counts, and its rate - what the score's
        # rate factor is taken from - and rate_ratio leave them out
        r = self.run_one("latency-1m", "zrk", zrk_json(11994, 5))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("SAVED rps=3998 rate_ratio=0.9995", r.stdout)
        self.assertIn("rate_ratio 0.9995 ===", r.stdout)

    def test_a_fixed_rate_run_with_too_many_errors_is_not_saved(self):
        r = self.run_one("latency-1m", "zrk", json.dumps(ZRK))
        self.assertNotEqual(r.returncode, 0, r.stdout)
        self.assertIn("run 1 failed: 600 of 11999 answers were not 2xx", r.stderr)
        self.assertNotIn("SAVED", r.stdout)


if __name__ == "__main__":
    unittest.main()
