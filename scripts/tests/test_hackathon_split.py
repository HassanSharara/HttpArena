"""scripts/hackathon/lib.sh: the htcpcp test's split of the bench host between the pot and gcannon."""

import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def split(cpus, **env):
    """(server cpuset, gcannon cpuset, gcannon threads) as lib.sh sets them on a box of `cpus` CPUs."""
    script = ('nproc() { echo "$NPROC"; }; export -f nproc; cd "$1"; '
              'source scripts/hackathon/lib.sh >/dev/null 2>&1; '
              'printf "%s\\n%s\\n%s\\n" "$(cut -d"|" -f3 <<< "${PROFILES[htcpcp]}")" "$GCANNON_CPUS" "$THREADS"')
    base = {"PATH": "/usr/bin:/bin", "NPROC": str(cpus)}
    out = subprocess.run(["bash", "-c", script, "_", str(ROOT)], capture_output=True, text=True,
                         env={**base, **env}, check=True).stdout.split("\n")
    return out[0], out[1], int(out[2])


def expand(cpuset):
    cpus = set()
    for part in cpuset.split(","):
        lo, _, hi = part.partition("-")
        cpus.update(range(int(lo), int(hi or lo) + 1))
    return cpus


class SplitTests(unittest.TestCase):
    def test_the_bench_host_gives_the_pot_16_cores_and_gcannon_48(self):
        server, gcannon, threads = split(128)
        self.assertEqual((server, gcannon, threads), ("0-15,64-79", "16-63,80-127", 96))
        s, g = expand(server), expand(gcannon)
        self.assertEqual(len(s), 32)
        self.assertEqual(len(g), threads)
        self.assertFalse(s & g)
        self.assertEqual(s | g, set(range(128)))
        # whole cores only: CPU N's SMT sibling is N+64, and it sits on the same side
        for side in (s, g):
            self.assertTrue(all((n + 64 if n < 64 else n - 64) in side for n in side))
        # and whole CCXs of 4 cores, so neither side shares an L3 with the other
        self.assertEqual({n // 4 for n in s if n < 64}, {0, 1, 2, 3})

    def test_a_smaller_box_keeps_the_main_harness_fallback(self):
        server, gcannon, threads = split(32)
        self.assertEqual((gcannon, threads), ("16-31", 64))
        self.assertGreater(max(expand(server)), 31)   # does not fit, so framework_start uses every CPU

    def test_the_knobs_override_the_split(self):
        self.assertEqual(split(128, HK_SERVER_CPUS="0-7,64-71", HK_GCANNON_CPUS="8-63,72-127", HK_THREADS="112"),
                         ("0-7,64-71", "8-63,72-127", 112))


if __name__ == "__main__":
    unittest.main()
