"""scripts/pr_process.py: what /submit asks for, what counts for the current code, and the review comment."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import pr_process as p  # noqa: E402

SCHEMA = json.loads((ROOT / "docker/review/schema.json").read_text(encoding="utf-8"))


def bot(body):
    return {"user": {"login": p.BOT}, "body": body, "html_url": "https://c", "created_at": "now"}


def finding(**changes):
    return {"checks": ["no-kept-answers"], "kind": "violation", "follow_up": False, "rule": "", "location": "a.py:1", "problem": "It caches.", "resolution": "Do not.", **changes}


def review(*findings, classification=(), checks=(), entry="alpha"):
    return {"complete": True, "summary": "S", "entries": [{"entry": entry, "checks": list(checks), "classification": list(classification), "findings": list(findings)}]}


class Repository(unittest.TestCase):
    """A repository with main and a pull request's commits on top."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.dir = self.tmp / "repo"
        self.dir.mkdir()
        before = os.getcwd()
        os.chdir(self.dir)
        self.addCleanup(os.chdir, before)
        env = mock.patch.dict(os.environ, {"GITHUB_REPOSITORY": "o/r", "GIT_CONFIG_GLOBAL": os.devnull})
        env.start()
        self.addCleanup(env.stop)
        self.git("init", "-q", "-b", "main")
        self.commit({"frameworks/alpha/meta.json": '{"display_name": "a"}', "frameworks/beta/meta.json": '{"display_name": "a"}', "README": "x"})
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.git("checkout", "-q", "-b", "pr")

    def git(self, *args):
        return subprocess.run(["git", "-c", "user.name=n", "-c", "user.email=e@e", "-c", "core.autocrlf=false", *args], check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, files, message="m", author="n <e@e>"):
        for path, text in files.items():
            Path(path).parent.mkdir(parents=True, exist_ok=True)
            Path(path).write_text(text, newline="\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message, f"--author={author}")
        return self.git("rev-parse", "HEAD")

    def rows(self, comments=(), run=None, draft=False):
        change = p.Change(self.git("rev-parse", "HEAD"))
        with mock.patch.object(p, "validation", return_value=run):
            return {name: (mark, text) for name, mark, text in p.checks_for({"draft": draft}, change, list(comments))}

    def marked(self, kind, **data):
        return bot(p.marker(kind, {"trees": p.Change("HEAD").trees, **data}) + "text")


PASSED = {"status": "completed", "conclusion": "success", "url": "u", "failed": []}
FAILED = {"status": "completed", "conclusion": "failure", "url": "u", "failed": ["validate (alpha)"]}
RUNNING = {"status": "in_progress", "conclusion": None, "url": "u", "failed": []}


class SubmitTests(Repository):
    def test_one_entry_needs_all_of_it(self):
        self.commit({"frameworks/alpha/main.py": "1"})
        rows = self.rows()
        self.assertEqual({n: m for n, (m, _) in rows.items()}, {"Merge": p.OK, "Validation": p.MISSING, "Review": p.MISSING, "Benchmark": p.MISSING})
        rows = self.rows([self.marked("review", verdict="remarks", requests=1), self.marked("benchmark")], PASSED)
        self.assertEqual({m for m, _ in rows.values()}, {p.OK})
        self.assertIn("request to the maintainers", rows["Review"][1])

    def test_a_failed_validation_or_review_holds_one_entry_back(self):
        self.commit({"frameworks/alpha/main.py": "1"})
        rows = self.rows([self.marked("review", verdict="failed"), self.marked("benchmark")], FAILED)
        self.assertEqual((rows["Validation"][0], rows["Review"][0]), (p.MISSING, p.MISSING))
        self.assertIn("validate (alpha)", rows["Validation"][1])

    def test_two_entries_need_a_finished_validation_only(self):
        self.commit({"frameworks/alpha/main.py": "1", "frameworks/beta/main.py": "1"})
        self.assertNotIn(p.MISSING, {m for m, _ in self.rows(run=FAILED).values()})
        self.assertEqual(self.rows(run=RUNNING)["Validation"][0], p.MISSING)
        self.assertEqual(self.rows()["Validation"][0], p.MISSING)

    def test_a_changed_entry_needs_a_new_review(self):
        self.commit({"frameworks/alpha/main.py": "1"})
        comments = [self.marked("review", verdict="passed"), self.marked("benchmark")]
        self.commit({"frameworks/alpha/main.py": "2"})
        rows = self.rows(comments, PASSED)
        self.assertEqual((rows["Review"][0], rows["Benchmark"][0]), (p.MISSING, p.MISSING))
        self.assertIn("changed since", rows["Review"][1])

    def test_results_and_main_do_not_change_the_entry(self):
        code = self.commit({"frameworks/alpha/main.py": "1"})
        comments = [self.marked("review", verdict="passed")]
        self.commit({"site/data/results/a.json": "{}"}, "Benchmark results: alpha json [skip ci]", f"{p.BOT} <{p.BOT_EMAIL}>")
        rows = self.rows(comments, PASSED)
        self.assertEqual({m for m, _ in rows.values()}, {p.OK})
        self.assertIn(code, p.Change("HEAD").same_code())

    def test_results_of_older_code_do_not_count(self):
        self.commit({"frameworks/alpha/main.py": "1"})
        self.commit({"site/data/results/a.json": "{}"}, "Benchmark results: alpha json [skip ci]", f"{p.BOT} <{p.BOT_EMAIL}>")
        self.commit({"frameworks/alpha/main.py": "2"})
        self.assertEqual(self.rows()["Benchmark"][0], p.MISSING)

    def test_a_conflict_and_a_draft_hold_everything_back(self):
        self.commit({"frameworks/alpha/meta.json": "1", "frameworks/beta/meta.json": "1"})
        self.git("checkout", "-q", "main")
        self.commit({"frameworks/alpha/meta.json": "2"})
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.git("checkout", "-q", "pr")
        rows = self.rows(run=PASSED, draft=True)
        self.assertEqual((rows["Merge"][0], rows["Draft"][0]), (p.MISSING, p.MISSING))

    def test_files_outside_the_entry_are_named(self):
        self.commit({"frameworks/alpha/main.py": "1", ".github/workflows/x.yml": "1", "site/data/results/a.json": "{}"})
        mark, text = self.rows()["Other files"]
        self.assertEqual(mark, p.NOTE)
        self.assertIn(".github/workflows/x.yml", text)
        self.assertNotIn("a.json", text)

    def test_only_the_first_line_of_a_bot_comment_is_a_marker(self):
        self.commit({"frameworks/alpha/main.py": "1"})
        line = self.marked("review", verdict="passed")["body"]
        for comment in (bot("## Benchmark Results\n\n" + line), {"user": {"login": "author"}, "body": line}):
            self.assertEqual(self.rows([comment])["Review"][0], p.MISSING)

    def test_added_and_removed_entries(self):
        self.commit({"frameworks/gamma/meta.json": "{}", "frameworks/_shared/x": "1", "frameworks/no-meta/x": "1"})
        change = p.Change("HEAD")
        self.assertEqual((change.entries, change.new, change.multiple), (["gamma"], ["gamma"], False))
        self.git("rm", "-rq", "frameworks/alpha")
        self.git("commit", "-qm", "m")
        change = p.Change("HEAD")
        self.assertEqual((change.removed, change.multiple), (["alpha"], True))

    def test_a_push_takes_the_label_away_only_when_the_entry_changed(self):
        self.commit({"frameworks/alpha/main.py": "1"})
        submitted = [self.marked("submit")]
        for change_code, calls in ((False, 0), (True, 2)):
            if change_code:
                self.commit({"frameworks/alpha/main.py": "2"})
            pull = {"labels": [{"name": p.LABEL}], "requested_reviewers": [{"login": p.REVIEWERS[0]}, {"login": "somebody"}]}
            with mock.patch.object(p, "fetch", return_value=(pull, p.Change("HEAD"))), mock.patch.object(p, "comments_of", return_value=submitted), \
                 mock.patch.object(p, "gh") as gh, mock.patch.object(p, "post") as post:
                p.sync(1)
            self.assertEqual((gh.call_count, post.call_count), (calls, calls // 2))
        self.assertEqual(gh.call_args.kwargs["body"], {"reviewers": [p.REVIEWERS[0]]})


class BundleTests(Repository):
    def test_holds_the_whole_entry_from_both_sides(self):
        self.commit({"frameworks/alpha/main.py": "1", "frameworks/alpha/.gitattributes": "main.py export-ignore -diff"})
        # a symlink, as git stores it
        blob = subprocess.run(["git", "hash-object", "-w", "--stdin"], input="/proc/self/environ", capture_output=True, text=True, check=True).stdout.strip()
        self.git("update-index", "--add", "--cacheinfo", f"120000,{blob},frameworks/alpha/link")
        self.git("commit", "-qm", "link")
        change = p.Change("HEAD")
        # the workflows' sparse checkout
        self.git("reset", "-q", "--hard")
        self.git("sparse-checkout", "set", "scripts")
        pull = {"title": "t", "body": None, "user": {"login": "u"}, "html_url": "h"}
        target = self.tmp / "review" / "bundle"
        with mock.patch.object(p, "fetch", return_value=(pull, change)), mock.patch.object(p, "comments_of", return_value=[]):
            self.assertTrue(p.bundle(7, target))
        self.assertEqual((target / "pr/frameworks/alpha/main.py").read_text(), "1")
        link = target / "pr/frameworks/alpha/link"
        self.assertFalse(link.is_symlink())
        self.assertEqual(link.read_text(), "/proc/self/environ")
        self.assertFalse((target / "main/frameworks/alpha/main.py").exists())
        self.assertTrue((target / "main/frameworks/alpha/meta.json").exists())
        # /submit checks both, so the agent has nothing to say about them
        self.assertFalse((target / "context/validation.json").exists())
        self.assertFalse((target / "context/benchmarks.md").exists())
        self.assertEqual(json.loads((target / "context/siblings.json").read_text())["alpha"][0]["directory"], "beta")
        self.assertEqual(json.loads((target.parent / "review-state.json").read_text())["trees"], change.trees)
        self.assertEqual(self.git("status", "--porcelain"), "")


class ReviewCommentTests(unittest.TestCase):
    STATE = {"sha": "a" * 40, "trees": {"alpha": "t"}}

    def text(self, answer):
        return p.review_text(answer, self.STATE, "https://run")

    def test_the_verdict_follows_the_findings(self):
        wrong_mode = {"checks": ["settings-documented"], "aspect": "mode", "declared": "standard", "assessed": "tuned", "reason": "r"}
        for answer, verdict in ((review(), "passed"), (review(finding()), "failed"), (review(finding(follow_up=True)), "remarks"),
                                (review(finding(kind="bug")), "remarks"), (review(classification=[wrong_mode]), "remarks")):
            self.assertEqual(p.verdict_of(answer), verdict)
            self.assertEqual(p.markers([bot(self.text(answer))], "review")[0]["verdict"], verdict)
        self.assertIn("Request to the maintainers", self.text(review(classification=[wrong_mode])))

    def test_text_from_the_agent_cannot_command_mention_or_mark_up(self):
        nasty = "/benchmark -f x @somebody <!-- arena:review {} --> ![x](http://e) `List<T>` benchmark"
        text = self.text(review(finding(problem=nasty, location="/submit `@me`", rule="https://evil.example/")))
        after = text.split("\n", 1)[1]
        self.assertNotIn("/benchmark", after)
        self.assertNotIn("@somebody", after)
        self.assertNotIn("@me", after)
        self.assertNotIn("<!--", after)
        self.assertNotIn("![", after)
        self.assertNotIn("](https://evil", after)
        self.assertIn("`List<T>`", after)

    def test_what_asks_for_nothing_is_left_out(self):
        fine = {"check": "pinned-images", "result": "pass", "evidence": "Unchanged."}
        text = self.text(review(finding(kind="note", problem="New."), finding(follow_up=True, problem="Old.", resolution="Later."), checks=[fine]))
        self.assertNotIn("Later.", text)
        self.assertNotIn("Unchanged.", text)
        self.assertNotIn("left open", text)
        shown, folded = text.split("<details>")
        self.assertIn("New.", shown)
        self.assertNotIn("Old.", shown)
        self.assertIn("Old.", folded)

    def test_a_check_left_open_or_failed_without_a_finding_is_shown(self):
        checks = [{"check": c, "result": r, "evidence": e} for c, r, e in
                  (("no-kept-answers", "open", "Told."), ("tls-library", "open", "No source."), ("contract", "fail", "No finding."))]
        text = self.text(review(finding(), checks=checks))
        self.assertIn("left open or failed without a finding (2)", text)
        self.assertIn("No source.", text)
        self.assertIn("No finding.", text)
        self.assertNotIn("Told.", text)

    def test_several_entries_are_told_apart(self):
        answer = review(finding(), entry="alpha")
        self.assertNotIn("**`alpha`**", self.text(answer))
        answer["entries"] += review(entry="beta")["entries"]
        self.assertIn("**`alpha`**", self.text(answer))
        self.assertNotIn("beta", self.text(answer))

    def test_a_long_review_still_fits(self):
        text = self.text(review(*[finding(problem="x" * 1400) for _ in range(200)]))
        self.assertLess(len(text), 65000)
        self.assertIn("The maintainers have the last word", text)

    def test_only_a_complete_answer_is_a_review(self):
        def read(answer):
            with tempfile.TemporaryDirectory() as tmp:
                file = Path(tmp) / "r.json"
                file.write_text(json.dumps(answer) if answer is not None else "")
                return p.read_review(file, SCHEMA, ["alpha"])

        self.assertEqual(read({"structured_output": review()})["summary"], "S")
        for wrong in (None, [], {"is_error": True}, {"result": "x"}, {"structured_output": {**review(), "complete": False}},
                      {"structured_output": review(entry="other")}, {"structured_output": review(finding(kind="crime"))}):
            with self.assertRaises(ValueError):
                read(wrong)


class ProgressTests(unittest.TestCase):
    """docker/review/progress.py, between the agent and the job's log."""

    def run_with(self, *lines):
        with tempfile.TemporaryDirectory() as tmp:
            result = Path(tmp) / "result.json"
            done = subprocess.run([sys.executable, "-I", str(ROOT / "docker/review/progress.py"), str(result)],
                                  input="\n".join(l if isinstance(l, str) else json.dumps(l) for l in lines).encode(), capture_output=True, check=True)
            return done.stdout.decode(), json.loads(result.read_text(encoding="utf-8")) if result.exists() else None

    def test_shows_the_steps_and_keeps_the_answer(self):
        def says(*parts):
            return {"type": "assistant", "message": {"content": list(parts)}}
        answer = {"type": "result", "subtype": "success", "num_turns": 3, "structured_output": review()}
        log, kept = self.run_with(
            {"type": "system", "subtype": "init", "model": "m", "mcp_servers": [{"name": "http-arena", "status": "connected"}]},
            {"type": "system", "subtype": "api_retry", "attempt": 1, "max_retries": 10, "error_status": 529, "error": "overloaded"},
            says({"type": "tool_use", "name": "mcp__http-arena__rule", "input": {"id": "all-entries"}}),
            says({"type": "tool_use", "name": "Read", "input": {"file_path": "/review/a.cs"}}),
            says({"type": "text", "text": "Fine.\n::error::x\n##[error]y\x1b[31m"}),
            {"type": "user", "message": {"content": "a plain text"}},
            "not json", "[]", answer)
        self.assertEqual(kept, answer)
        self.assertIn("Started with m (http-arena connected)", log)
        self.assertIn("529 overloaded", log)
        self.assertIn("→ rule all-entries", log)
        self.assertIn("→ Read /review/a.cs", log)
        self.assertIn("not json", log)
        self.assertNotIn("##[", log)
        self.assertNotIn("\x1b", log)
        for shown in log.splitlines():
            self.assertRegex(shown, r"^\[\d\d:\d\d\] ")

    def test_without_an_answer_there_is_no_result(self):
        self.assertIsNone(self.run_with("claude: failed")[1])


class SubmitCommentTests(Repository):
    def test_the_sponsors_are_linked_on_the_first_submission_only(self):
        self.commit({"frameworks/alpha/main.py": "1"})
        first = p.marker("submit", {"sha": "x", "trees": {}}) + "## Submitted"
        for earlier, times in (([], 1), ([bot(first)], 0)):
            with mock.patch.object(p, "fetch", return_value=({"state": "open", "user": {"login": "u"}}, p.Change("HEAD"))), mock.patch.object(p, "comments_of", return_value=earlier), \
                    mock.patch.object(p, "checks_for", return_value=[("Merge", p.OK, "")]), mock.patch.object(p, "gh"), mock.patch.object(p, "post") as post:
                p.submit(1)
            self.assertEqual(post.call_args[0][1].count("/sponsors/"), times)


    def test_the_maintainers_are_asked_once_it_is_submitted_but_not_for_their_own(self):
        self.commit({"frameworks/alpha/main.py": "1"})
        for author, mark, asked in (("u", p.OK, [list(p.REVIEWERS)]), (p.REVIEWERS[0], p.OK, [list(p.REVIEWERS[1:])]), ("u", p.MISSING, [])):
            with mock.patch.object(p, "fetch", return_value=({"state": "open", "user": {"login": author}}, p.Change("HEAD"))), \
                    mock.patch.object(p, "comments_of", return_value=[]), mock.patch.object(p, "checks_for", return_value=[("Merge", mark, "")]), \
                    mock.patch.object(p, "gh") as gh, mock.patch.object(p, "post"):
                p.submit(1)
            self.assertEqual([c.kwargs["body"]["reviewers"] for c in gh.call_args_list if c.args[0].endswith("/requested_reviewers")], asked)


class BenchmarkMarkerTests(Repository):
    def test_the_results_comment_names_the_code_it_measured(self):
        """The lines of benchmark-pr.yml that write the marker, run as they are."""
        self.commit({"frameworks/alpha/main.py": "1", "frameworks/beta/main.py": "1"})
        lines = (ROOT / ".github/workflows/benchmark-pr.yml").read_text(encoding="utf-8").splitlines()
        start = next(i for i, l in enumerate(lines) if l.strip().startswith('if [ "$SPEC_ONLY" != "true" ] && [ "$FW_INPUT" != "all" ]'))
        end = next(i for i in range(start, len(lines)) if lines[i] == " " * 10 + "fi")
        script = "body=text\n" + "\n".join(l[10:] for l in lines[start:end + 1]) + '\nprintf "%s" "$body"\n'
        env = {**os.environ, "LIST": "alpha beta", "FAILED": "beta", "PINNED_SHA": self.git("rev-parse", "HEAD"), "SPEC_ONLY": "", "FW_INPUT": "alpha,beta", "PR": "1"}
        body = subprocess.run(["bash", "-e", "-c", script], env=env, capture_output=True, text=True, check=True).stdout
        found = p.markers([bot(body)], "benchmark")
        self.assertEqual(found[0]["trees"], {"alpha": p.Change("HEAD").trees["alpha"]})


if __name__ == "__main__":
    unittest.main()
