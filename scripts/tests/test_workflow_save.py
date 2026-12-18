"""benchmark-pr.yml's "Commit saved results" step, run as written against local repos.

Two runs asked for on one pull request are both pinned to the head they were asked on.
The second saves onto the first one's results commit, and must keep what that commit
saved: once it copied its whole results files and every log of the entry over it (#1972).

A fork this repository cannot push to (an organization's, or a personal one without
"Allow edits from maintainers") gets the same results on results/pr-<n> here instead,
off main, with a pull request of their own (#2017).
"""
import json
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]
TOKEN = "T"

# A stand-in for gh: logs every call, answers the pull request lookup with $GH_PR_DATA and
# the open results pull request lookup with $GH_OPEN_PR, and opens a pull request only when
# $GH_NEW_PR names one, as when Actions may not create pull requests.
GH = """#!/bin/sh
echo "$*" >> "$GH_LOG"
if [ "$1" = api ]; then
  case "$2" in
    *"pulls?"*) echo "$GH_OPEN_PR" ;;
    *) echo "$GH_PR_DATA" ;;
  esac
elif [ "$1 $2" = "pr create" ]; then
  [ -n "$GH_NEW_PR" ] || { echo "GitHub Actions is not permitted to create or approve pull requests" >&2; exit 1; }
  echo "$GH_NEW_PR"
fi
exit 0
"""


def save_step_script():
    """The run: block of the "Commit saved results" step."""
    lines = (ROOT / ".github/workflows/benchmark-pr.yml").read_text().splitlines()
    start = next(i for i, line in enumerate(lines) if line.strip() == "- name: Commit saved results")
    run = next(i for i in range(start, len(lines)) if lines[i].strip() == "run: |")
    body, indent = [], None
    for line in lines[run + 1:]:
        if not line.strip():
            body.append("")
            continue
        depth = len(line) - len(line.lstrip())
        indent = depth if indent is None else indent
        if depth < indent:
            break
        body.append(line[indent:])
    return "\n".join(body).replace("${{ github.repository }}", "o/r") + "\n"


def results_file(rows):
    """A results file as rebuild_site_data.merge_results writes it."""
    return json.dumps({"framework": "alpha", "results": dict(sorted(rows.items()))}, indent=2) + "\n"


class SaveStepTests(unittest.TestCase):
    def setUp(self):
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.env = {**os.environ, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull,
                    "GIT_AUTHOR_NAME": "Test", "GIT_COMMITTER_NAME": "Test",
                    "GIT_AUTHOR_EMAIL": "test@example.com", "GIT_COMMITTER_EMAIL": "test@example.com"}
        self.origin = self.tmp / "origin"
        self.origin.mkdir()
        self.git(self.origin, "init", "-q", "-b", "main")
        self.write(self.origin, {
            "scripts/rebuild_site_data.py": (ROOT / "scripts/rebuild_site_data.py").read_text(),
            "frameworks/a/meta.json": '{"display_name": "alpha"}\n',
            "site/data/results/alpha.json": results_file({"p1-100": {"framework": "alpha", "rps": 1},
                                                          "p2-100": {"framework": "alpha", "rps": 2}}),
            "site/static/logs/p1/100/a.log": "p1 before\n",
            "site/static/logs/p2/100/a.log": "p2 before\n",
            "site/data/spec/a.json": '{"score": 0}\n',
            "site/data/current.json": '{"host": 0}\n',
        })
        self.python(self.origin, "r.rebuild_frameworks_json(Path('.'), Path('site/data'))")
        self.commit(self.origin, "base")
        self.git(self.origin, "checkout", "-q", "-b", "feature")
        self.write(self.origin, {"frameworks/a/server.txt": "the change under test\n"})
        self.ran = self.commit(self.origin, "the pull request")
        # main moves on, so the job's checkout is a merge
        self.git(self.origin, "checkout", "-q", "main")
        self.write(self.origin, {"site/static/logs/p1/100/b.log": "another entry\n"})
        self.commit(self.origin, "main: another entry's log")
        # another run, asked for at the same time, saved first
        self.git(self.origin, "checkout", "-q", "feature")
        self.write(self.origin, {
            "site/data/results/alpha.json": results_file({"p1-100": {"framework": "alpha", "rps": 1},
                                                          "p2-100": {"framework": "alpha", "rps": 22}}),
            "site/static/logs/p2/100/a.log": "p2 by the other run\n",
            "site/static/logs/p4/100/a.log": "p4 by the other run\n",
            "site/data/spec/a.json": '{"score": 1}\n',
        })
        self.other = self.commit(self.origin, "the other run's results")
        self.git(self.origin, "checkout", "-q", "main")
        self.git(self.origin, "update-ref", "refs/pull/1/head", self.other)

        self.stubs = self.tmp / "bin"
        self.stubs.mkdir()
        gh = self.stubs / "gh"
        gh.write_text(GH)
        gh.chmod(0o755)

    def git(self, repo, *args):
        return subprocess.run(["git", "-C", str(repo), *args], env=self.env, capture_output=True,
                              text=True, check=True).stdout.strip()

    def write(self, repo, files):
        for name, text in files.items():
            path = repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)

    def commit(self, repo, message):
        self.git(repo, "add", "-A")
        self.git(repo, "commit", "-q", "-m", message)
        return self.git(repo, "rev-parse", "HEAD")

    def checkout(self, sha, name="work"):
        """The bench job's checkout: the pinned commit, merged with main."""
        work = self.tmp / name
        subprocess.run(["git", "clone", "-q", "--no-local", str(self.origin), str(work)], env=self.env,
                       check=True)
        self.git(work, "checkout", "-q", "--detach", sha)
        self.git(work, "merge", "-q", "--no-edit", "origin/main")
        self.git(work, "config", f"url.{self.origin}.insteadOf",
                 f"https://x-access-token:{TOKEN}@github.com/o/r.git")
        return work

    def python(self, repo, call):
        """A call into the repository's own scripts/rebuild_site_data.py, as r."""
        subprocess.run(["python3", "-c", 'import sys; sys.path.insert(0, "scripts"); '
                        'import rebuild_site_data as r; from pathlib import Path; ' + call],
                       cwd=repo, env=self.env, check=True, capture_output=True)

    def fold(self, work, rows):
        """What benchmark.sh --save leaves: raw rows in results/, folded into site/data."""
        for key, row in rows.items():
            profile, conns = key.rsplit("-", 1)
            self.write(work, {f"results/{profile}/{conns}/a.json": json.dumps(row)})
        self.python(work, "r.merge_results(Path('results'), Path('site/data'))")

    def save(self, work, now, pinned, head_repo="o/r", can_modify="false", owner="User", status=0, **env):
        """The step, for a pull request whose head is in head_repo; the API's answer for it is
        head ref, head repository, head commit, maintainer_can_modify and owner type."""
        script = save_step_script()
        self.assertNotIn("${{", script)
        result = subprocess.run(
            ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script], cwd=work,
            env={**self.env, "PATH": f"{self.stubs}:{os.environ['PATH']}", "GH_TOKEN": TOKEN,
                 "GH_LOG": str(self.tmp / "gh.log"),
                 "GH_PR_DATA": f"feature {head_repo} {now} {can_modify} {owner}",
                 "GH_OPEN_PR": "", "GH_NEW_PR": "",
                 "RUNNER_TEMP": str(self.tmp / "runner"), "GITHUB_WORKSPACE": str(work),
                 "LIST": "a", "COUNT": "1", "PROFILE": "", "SPEC_ONLY": "", "RESILIENCE_ONLY": "",
                 "PINNED_SHA": pinned, "PR": "1", **env},
            capture_output=True, text=True)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return result.stdout

    def saved(self, name, branch="feature", repo=None):
        found = subprocess.run(["git", "-C", str(repo or self.origin), "show", f"{branch}:{name}"],
                               env=self.env, capture_output=True, text=True)
        return found.stdout if found.returncode == 0 else None

    def gh_calls(self):
        log = self.tmp / "gh.log"
        return log.read_text() if log.exists() else ""

    def branch(self, name, repo=None):
        """The commit a branch points at, or None."""
        found = subprocess.run(["git", "-C", str(repo or self.origin), "rev-parse", "-q", "--verify",
                                f"refs/heads/{name}"], env=self.env, capture_output=True, text=True)
        return found.stdout.strip() or None

    def fork_head(self):
        """The pull request as a fork has it: alpha's change, and a new entry, beta."""
        self.git(self.origin, "checkout", "-q", "-b", "fork-head", self.ran)
        self.write(self.origin, {"frameworks/b/meta.json": '{"display_name": "beta"}\n'})
        head = self.commit(self.origin, "a new entry")
        self.git(self.origin, "checkout", "-q", "main")
        return head

    def test_a_run_saved_onto_another_runs_results_keeps_them(self):
        work = self.checkout(self.ran)
        self.fold(work, {"p1-100": {"framework": "alpha", "rps": 11}})
        self.write(work, {"site/static/logs/p1/100/a.log": "p1 by this run\n",
                          "site/data/current.json": '{"host": 1}\n'})

        out = self.save(work, now=self.other, pinned=self.ran, PROFILE="p1")

        self.assertIn("saving onto it", out)
        self.assertEqual(self.git(self.origin, "rev-parse", "feature^"), self.other)
        self.assertEqual(json.loads(self.saved("site/data/results/alpha.json"))["results"], {
            "p1-100": {"framework": "alpha", "rps": 11}, "p2-100": {"framework": "alpha", "rps": 22}})
        self.assertEqual(self.saved("site/static/logs/p1/100/a.log"), "p1 by this run\n")
        self.assertEqual(self.saved("site/static/logs/p2/100/a.log"), "p2 by the other run\n")
        self.assertEqual(self.saved("site/static/logs/p4/100/a.log"), "p4 by the other run\n")
        self.assertEqual(self.saved("site/data/spec/a.json"), '{"score": 1}\n')
        self.assertEqual(self.saved("site/data/current.json"), '{"host": 1}\n')

    def test_a_spec_run_removing_the_entrys_scores_carries_the_removal_and_nothing_else(self):
        work = self.checkout(self.other)
        (work / "site/data/spec/a.json").unlink()
        self.write(work, {"results/spec/a/h1.json": '{"framework": "alpha", "rps": 0}\n'})

        self.save(work, now=self.other, pinned=self.other, SPEC_ONLY="true")

        self.assertEqual(self.git(self.origin, "rev-parse", "feature^"), self.other)
        self.assertIsNone(self.saved("site/data/spec/a.json"))
        changed = self.git(self.origin, "diff", "--name-only", self.other, "feature").split()
        self.assertNotIn("site/data/results/alpha.json", changed)
        self.assertNotIn("site/static/logs/p2/100/a.log", changed)


    def test_an_organizations_fork_gets_its_results_on_a_branch_and_a_pull_request_here(self):
        head = self.fork_head()
        work = self.checkout(head)
        self.fold(work, {"p1-100": {"framework": "alpha", "rps": 11}})
        self.write(work, {"site/static/logs/p1/100/a.log": "p1 by this run\n"})

        self.save(work, now=head, pinned=head, head_repo="org/HttpArena", owner="Organization",
                  PROFILE="p1", GH_NEW_PR="https://github.com/o/r/pull/9")

        self.assertEqual(self.branch("feature"), self.other)
        self.assertEqual(self.git(self.origin, "rev-parse", "results/pr-1^"), self.branch("main"))
        # only what the run measured, on main's files: p2 is main's, not the PR branch's 22
        self.assertEqual(json.loads(self.saved("site/data/results/alpha.json", "results/pr-1"))["results"], {
            "p1-100": {"framework": "alpha", "rps": 11}, "p2-100": {"framework": "alpha", "rps": 2}})
        self.assertEqual(self.saved("site/static/logs/p1/100/a.log", "results/pr-1"), "p1 by this run\n")
        # main's entries, and the pull request's new one, whose meta.json stays out of the commit
        self.assertEqual(sorted(json.loads(self.saved("site/data/frameworks.json", "results/pr-1"))),
                         ["alpha", "beta"])
        self.assertEqual(sorted(self.git(self.origin, "diff", "--name-only", "main", "results/pr-1").split()),
                         ["site/data/frameworks.json", "site/data/results/alpha.json",
                          "site/static/logs/p1/100/a.log"])
        calls = self.gh_calls()
        self.assertIn("pr create --repo o/r --base main --head results/pr-1 --title Results for #1", calls)
        comment = calls[calls.index("pr comment 1"):]
        self.assertIn("saved in https://github.com/o/r/pull/9", comment)
        self.assertIn("`org/HttpArena` is an organization's fork", comment)

    def test_a_later_run_adds_its_results_to_the_results_branch(self):
        head = self.fork_head()
        first = self.checkout(head, "first")
        self.fold(first, {"p1-100": {"framework": "alpha", "rps": 11}})
        self.write(first, {"site/static/logs/p1/100/a.log": "p1 by the first run\n"})
        self.save(first, now=head, pinned=head, head_repo="org/HttpArena", owner="Organization",
                  PROFILE="p1", GH_NEW_PR="https://github.com/o/r/pull/9")
        saved_first = self.branch("results/pr-1")
        (self.tmp / "gh.log").unlink()

        second = self.checkout(head, "second")
        self.fold(second, {"p2-100": {"framework": "alpha", "rps": 33}})
        self.write(second, {"site/static/logs/p2/100/a.log": "p2 by the second run\n"})
        self.save(second, now=head, pinned=head, head_repo="org/HttpArena", owner="Organization",
                  PROFILE="p2", GH_OPEN_PR="https://github.com/o/r/pull/9")

        self.assertEqual(self.git(self.origin, "rev-parse", "results/pr-1^"), saved_first)
        self.assertEqual(json.loads(self.saved("site/data/results/alpha.json", "results/pr-1"))["results"], {
            "p1-100": {"framework": "alpha", "rps": 11}, "p2-100": {"framework": "alpha", "rps": 33}})
        self.assertEqual(self.saved("site/static/logs/p1/100/a.log", "results/pr-1"), "p1 by the first run\n")
        self.assertEqual(self.saved("site/static/logs/p2/100/a.log", "results/pr-1"), "p2 by the second run\n")
        self.assertEqual(sorted(json.loads(self.saved("site/data/frameworks.json", "results/pr-1"))),
                         ["alpha", "beta"])
        calls = self.gh_calls()
        self.assertNotIn("pr create", calls)
        self.assertIn("saved in https://github.com/o/r/pull/9", calls)

    def test_a_personal_fork_without_maintainer_edits_is_told_how_to_take_them_itself(self):
        work = self.checkout(self.ran)
        self.fold(work, {"p1-100": {"framework": "alpha", "rps": 11}})

        # Actions may not open the pull request: the comment links to the form instead
        self.save(work, now=self.ran, pinned=self.ran, head_repo="u/HttpArena", PROFILE="p1")

        self.assertEqual(self.branch("feature"), self.other)
        self.assertEqual(self.git(self.origin, "rev-parse", "results/pr-1^"), self.branch("main"))
        comment = self.gh_calls()[self.gh_calls().index("pr comment 1"):]
        self.assertIn("https://github.com/o/r/compare/main...results/pr-1?expand=1&title=Results+for+%231", comment)
        self.assertIn("*Allow edits from maintainers* is off. Turn it on", comment)

    def test_a_personal_fork_with_maintainer_edits_takes_the_results_on_its_branch(self):
        fork = self.tmp / "fork.git"
        subprocess.run(["git", "clone", "-q", "--bare", str(self.origin), str(fork)], env=self.env, check=True)
        work = self.checkout(self.other)
        self.git(work, "config", f"url.{fork}.insteadOf", f"https://x-access-token:{TOKEN}@github.com/u/HttpArena.git")
        self.fold(work, {"p1-100": {"framework": "alpha", "rps": 11}})

        self.save(work, now=self.other, pinned=self.other, head_repo="u/HttpArena", can_modify="true",
                  PROFILE="p1")

        self.assertEqual(self.git(fork, "rev-parse", "feature^"), self.other)
        self.assertEqual(json.loads(self.saved("site/data/results/alpha.json", repo=fork))["results"], {
            "p1-100": {"framework": "alpha", "rps": 11}, "p2-100": {"framework": "alpha", "rps": 22}})
        self.assertIsNone(self.branch("results/pr-1"))
        self.assertNotIn("pr create", self.gh_calls())

    def test_a_branch_that_changed_the_entry_since_saves_nothing_anywhere(self):
        work = self.checkout(self.ran)
        self.fold(work, {"p1-100": {"framework": "alpha", "rps": 11}})
        self.git(self.origin, "checkout", "-q", "feature")
        self.write(self.origin, {"frameworks/a/server.txt": "changed again\n"})
        moved = self.commit(self.origin, "the entry, changed after the run was asked for")
        self.git(self.origin, "checkout", "-q", "main")
        self.git(self.origin, "update-ref", "refs/pull/1/head", moved)

        self.save(work, now=moved, pinned=self.ran, head_repo="org/HttpArena", owner="Organization",
                  PROFILE="p1", status=1)

        self.assertIsNone(self.branch("results/pr-1"))
        self.assertIn("changed the entries this run measured", self.gh_calls())

    def test_nothing_outside_site_data_and_logs_is_committed(self):
        work = self.checkout(self.ran)
        self.write(work, {".github/x.json": "{}\n"})

        # a framework name that climbs out of site/: its "scores" would be .github/x.json
        out = self.save(work, now=self.ran, pinned=self.ran, head_repo="org/HttpArena", owner="Organization",
                        LIST="a ../../../.github/x", SPEC_ONLY="true", status=1)

        self.assertIn("outside site/data and site/static/logs\n.github/x.json", out)
        self.assertIsNone(self.branch("results/pr-1"))


if __name__ == "__main__":
    unittest.main()
