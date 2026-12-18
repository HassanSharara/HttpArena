"""The -mem rank badges: the board's composite with its Memory efficiency toggle
on (mem=1), written beside every other badge by write_badges() and checked
against the board's own code by check_badge_parity.js."""

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import gen_leaderboard_data as g  # noqa: E402

FRAMEWORKS = ("flagship", "emerging")


def profile(pid, conns, category="Connection"):
    return {"id": pid, "label": pid, "category": category, "conns": conns,
            "scoredConns": conns, "scored": True, "engineScored": True,
            "infraScored": False}


def row(fw, lang, rps, memory=None):
    r = {"fw": fw, "lang": lang, "rps": rps}
    if memory:
        r["memory"] = memory
    return r


def standard(t="flagship", **extra):
    return {"type": t, "mode": "standard", **extra}


# Two h1 profiles, one with two scored connection counts, and an h2 one.
PROFILES = [profile("baseline", [4096]), profile("pair", [256, 1024]),
            profile("baseline-h2", [256], "HTTP/2")]
META = {
    "lean": standard(),
    "fat": standard(cmp={"middleware": False}),
    "nomem": standard("emerging"),
    "partial": standard("emerging"),
    "tuned": {"type": "flagship", "mode": "tuned"},
    "eng-a": standard("engine"),
    "eng-b": standard("engine"),
}
RESULTS = {
    "baseline-4096": [
        row("lean", "Rust", 900, "10MiB"), row("fat", "Rust", 1000, "100MiB"),
        # no memory figure anywhere
        row("nomem", "Go", 950), row("partial", "Go", 700, "40MiB"),
        row("tuned", "Rust", 990, "60MiB"),
        row("eng-a", "C", 2000, "5MiB"), row("eng-b", "C", 1800, "4MiB"),
    ],
    "pair-256": [
        row("lean", "Rust", 500, "20MiB"), row("fat", "Rust", 520, "200MiB"),
        row("nomem", "Go", 480), row("partial", "Go", 600, "30MiB"),
        row("tuned", "Rust", 510, "50MiB"),
    ],
    "pair-1024": [
        row("lean", "Rust", 500, "20MiB"), row("fat", "Rust", 520, "200MiB"),
        # a figure for one of its two connection counts only
        row("nomem", "Go", 480), row("partial", "Go", 600),
        row("tuned", "Rust", 510, "50MiB"),
    ],
    "baseline-h2-256": [
        row("lean", "Rust", 400, "15MiB"), row("fat", "Rust", 450, "300MiB"),
        row("nomem", "Go", 420),
    ],
}


def write_badges(out):
    """write_badges() on the data above, into out/site/generated/badge."""
    with mock.patch.object(g, "BADGE_OUT", out / "site" / "generated" / "badge"):
        return g.write_badges(PROFILES, RESULTS, META)


class MemoryBonusTests(unittest.TestCase):
    """badge_composite(use_mem=True) is computeComposite() with state.useMem."""

    def scores(self, results, use_mem):
        profiles = [profile("baseline", [4096])]
        meta = {fw: standard() for fw in ("A", "B", "C")}
        agg = g.badge_aggregate(profiles, results)
        return dict(g.badge_composite(agg, profiles, meta, "h1", FRAMEWORKS,
                                      use_mem=use_mem))

    def test_the_bonus_is_the_one_the_scoring_docs_work_through(self):
        # The example in docs/scoring/composite-score: A is 5x as fast, B leaner.
        results = {"baseline-4096": [row("A", "Rust", 500000, "50MiB"),
                                     row("B", "Rust", 100000, "20MiB")]}
        self.assertEqual(self.scores(results, False), {"A": 1000.0, "B": 200.0})
        on = self.scores(results, True)
        self.assertAlmostEqual(on["A"], 1000 + 0.5 * 894.427, places=2)
        self.assertAlmostEqual(on["B"], 200 + 500, places=9)

    def test_an_entry_without_a_memory_figure_keeps_its_score_and_its_place(self):
        results = {"baseline-4096": [row("A", "Rust", 500000, "50MiB"),
                                     row("B", "Rust", 100000, "20MiB"),
                                     row("C", "Rust", 300000)]}
        off, on = self.scores(results, False), self.scores(results, True)
        self.assertEqual(set(on), set(off))
        self.assertEqual(on["C"], off["C"])
        self.assertEqual(off["C"], 600.0)
        # and it does not move anyone else's bonus
        self.assertAlmostEqual(on["B"], 700, places=9)


class MemBadgeTests(unittest.TestCase):
    """The -mem set written beside the rest, and what it says and links to."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.tmp.name)
        cls.written, cls.index = write_badges(cls.root)
        cls.out = cls.root / "site" / "generated" / "badge"

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def doc(self, slug, name):
        return json.loads((self.out / slug / name).read_text())

    def test_every_badge_has_a_mem_twin_and_nothing_else_is_added(self):
        files = {p.relative_to(self.out).as_posix() for p in self.out.rglob("*.json")
                 if p.name != "index.json"}
        mem = {f for f in files if f.endswith("-mem.json")}
        self.assertTrue(mem)
        self.assertEqual({f[:-len("-mem.json")] + ".json" for f in mem}, files - mem)
        self.assertEqual(self.written, len(files))

    def test_a_mem_badge_says_so_and_ranks_the_same_field(self):
        for slug, e in self.index.items():
            for scope, sc in e["scopes"].items():
                plain = {k for k in sc if not k.endswith("Mem")}
                self.assertEqual(set(sc), plain | {k + "Mem" for k in plain}, (slug, scope))
                for k in plain:
                    self.assertEqual(sc[k]["of"], sc[k + "Mem"]["of"], (slug, scope, k))
        lean = self.doc("lean", "h1-mem.json")
        self.assertEqual(lean["label"], "HTTP Arena H/1.1 + memory")
        self.assertEqual(self.doc("lean", "h1.json")["label"], "HTTP Arena H/1.1")
        self.assertEqual(self.doc("lean", "h2-rust-mem.json")["label"],
                         "HTTP Arena H/2 + memory")

    def test_the_toggle_reorders_the_field(self):
        h1 = {fw: self.index[fw]["scopes"]["h1"] for fw in ("lean", "fat", "nomem")}
        self.assertEqual((h1["fat"]["default"]["rank"], h1["fat"]["default"]["of"]), (1, 4))
        self.assertEqual((h1["lean"]["defaultMem"]["rank"], h1["lean"]["defaultMem"]["of"]), (1, 4))
        self.assertEqual(self.doc("lean", "h1-mem.json")["message"], "#1 of 4")
        # no memory figure, no bonus: the same score, so it sinks to last
        self.assertEqual(h1["nomem"]["defaultMem"]["score"], h1["nomem"]["default"]["score"])
        self.assertEqual(h1["nomem"]["defaultMem"]["rank"], 4)

    def test_a_mem_badge_links_to_the_board_with_the_toggle_on(self):
        for e in self.index.values():
            for sc in e["scopes"].values():
                for k, d in sc.items():
                    if k.endswith("Mem"):
                        self.assertTrue(d["link"].endswith("&mem=1"), d["link"])
                        self.assertEqual(d["link"][:-len("&mem=1")], sc[k[:-3]]["link"])
                        self.assertIn("-mem.json)", d["markdown"])
                        self.assertIn("](%s)" % d["link"], d["markdown"])
                    else:
                        self.assertNotIn("mem=", d["link"])
        self.assertEqual(self.index["lean"]["scopes"]["h1"]["byLanguageMem"]["link"],
                         "https://http-arena.com/#type=emerging,flagship&tuned=0&lang=Rust&mem=1")
        self.assertEqual(
            self.index["lean"]["scopes"]["h1"]["defaultMem"]["markdown"],
            "[![HTTP Arena H/1.1 + memory](https://img.shields.io/endpoint?url="
            "https://http-arena.com/badge/lean/h1-mem.json)]"
            "(https://http-arena.com/#type=emerging,flagship&tuned=0&mem=1)")

    def test_a_tuned_entry_default_mem_badge_is_its_with_tuned_one(self):
        sc = self.index["tuned"]["scopes"]["h1"]
        self.assertEqual(sc["defaultMem"]["rank"], sc["withTunedMem"]["rank"])
        self.assertEqual(sc["defaultMem"]["of"], sc["withTunedMem"]["of"])
        self.assertTrue((self.out / "tuned" / "h1-mem.json").is_file())


@unittest.skipUnless(shutil.which("node"), "node runs the board's own scoring")
class BoardParityTests(unittest.TestCase):
    def test_the_board_agrees_on_entries_with_gaps_in_their_memory_figures(self):
        # The published data has a memory figure on every row, so the gaps are
        # only ever checked here: check_badge_parity.js, unchanged, run on a
        # copy of the board over the data above.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_badges(root)
            (root / "scripts").mkdir()
            shutil.copy(ROOT / "scripts" / "check_badge_parity.js", root / "scripts")
            board = root / "site" / "leaderboard"
            board.mkdir(parents=True)
            shutil.copy(ROOT / "site" / "leaderboard" / "index.html", board)
            (board / "data.js").write_text("window.LB_DATA = " + json.dumps(
                {"profiles": PROFILES, "results": RESULTS, "meta": META}) + ";\n")
            run = subprocess.run(["node", str(root / "scripts" / "check_badge_parity.js")],
                                 capture_output=True, text=True, timeout=120, check=False)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("badge parity ok", run.stdout)


if __name__ == "__main__":
    unittest.main()
