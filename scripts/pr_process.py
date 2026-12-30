#!/usr/bin/env python3
"""The pull request process: the welcome comment, /review and /submit.

A pull request that changes an entry goes through four things, as often as its author likes:
validation (validate.yml, on every push), a review (/review), benchmarks (/benchmark, the queue)
and the submission (/submit), which checks the other three and hands the pull request to the
maintainers with a label. The order is a recommendation: first correct, then measured.
site/content/docs/add-framework/pull-requests.md is the contributor's side of it.

  welcome   pr-process.yml, when a pull request is opened: the comment explaining the process.
  sync      pr-process.yml, on a push: takes the label away when a submitted entry changed.
  submit    pr-process.yml, for /submit: checks the pull request, then labels it or says what is missing.
  bundle    review.yml: writes what the reviewing agent reads into a directory.
  comment   review.yml: turns the agent's findings into the comment on the pull request.

What was validated, measured or reviewed is matched to the pull request by the git trees of the
entries it touches, not by its head commit: a benchmark run commits its results to the branch (with
[skip ci], so without a validation of its own), and main gets merged in. Neither changes the entry.

A comment that later runs rely on carries a marker, a line of JSON in an HTML comment. It counts
only as the first line of a comment by github-actions[bot]: results comments quote the logs of the
entry further down, which can print anything.

The pull request's files are read through git and never run. Standard library only; GitHub through
gh. Environment: GITHUB_REPOSITORY, GH_TOKEN, PR_NUMBER.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path

LABEL = "submitted"
# asked for a review by /submit; .github/CODEOWNERS leaves the entries out, so that nobody is asked before
REVIEWERS = ("MDA2AV", "Kaliumhexacyanoferrat")
BOT = "github-actions[bot]"
BOT_EMAIL = "github-actions[bot]@users.noreply.github.com"
SITE = "https://http-arena.com"
DOCS = SITE + "/docs/add-framework"

NAME = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
MARKER = re.compile(r"\A<!-- arena:([a-z]+) (\{.*\}) -->\s*$", re.M)

# how many commits back a validation or a results commit for the same code is looked for
MAX_COMMITS = 30

# GitHub takes 65536 characters
MAX_COMMENT = 60000


# ── git and GitHub ───────────────────────────────────────────────────────────────────────────

def git(*args, check=True, env=None) -> str:
    done = subprocess.run(["git", *args], capture_output=True, text=True, encoding="utf-8", errors="replace",
                          env={**os.environ, **(env or {})})
    if check and done.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)}: {done.stderr.strip()}")
    return done.stdout


def gh(path: str, *args, body=None):
    """A GitHub API call; the parsed answer, or None where there is none."""
    command = ["gh", "api", path, *args]
    if body is not None:
        command += ["--input", "-"]
    done = subprocess.run(command, input=None if body is None else json.dumps(body), capture_output=True, text=True, encoding="utf-8")
    if done.returncode != 0:
        raise RuntimeError(f"gh api {path}: {done.stderr.strip()}")
    return json.loads(done.stdout) if done.stdout.strip() else None


def repo() -> str:
    return os.environ["GITHUB_REPOSITORY"]


def post(number: int, body: str) -> None:
    gh(f"repos/{repo()}/issues/{number}/comments", "-X", "POST", body={"body": body})


def comments_of(number: int) -> list[dict]:
    pages = gh(f"repos/{repo()}/issues/{number}/comments?per_page=100", "--paginate", "--slurp") or []
    return [c for page in pages for c in page]


# ── what a pull request changes ──────────────────────────────────────────────────────────────

class Change:
    """The entries between main and a head commit, with the git tree each has there."""

    def __init__(self, head: str, base: str = "origin/main"):
        self.head = head
        self.base = git("merge-base", base, head).strip()
        self.files = [f for f in git("diff", "--name-only", "--no-renames", "-z", self.base, head).split("\0") if f]
        touched = sorted({f.split("/")[1] for f in self.files if f.startswith("frameworks/") and f.count("/") >= 2})
        touched = [t for t in touched if NAME.match(t) and not t.startswith("_")]
        self.entries = [t for t in touched if exists(head, f"frameworks/{t}/meta.json")]
        self.removed = [t for t in touched if t not in self.entries and exists(self.base, f"frameworks/{t}/meta.json")]
        self.new = [t for t in self.entries if not exists(self.base, f"frameworks/{t}/meta.json")]
        self.trees = trees_at(head, self.entries)

    @property
    def multiple(self) -> bool:
        return len(self.entries) + len(self.removed) > 1

    @property
    def outside(self) -> list[str]:
        """Changed files that are neither an entry's nor results."""
        inside = tuple(f"frameworks/{t}/" for t in self.entries + self.removed) + ("site/data/", "site/static/logs/")
        return [f for f in self.files if not f.startswith(inside)]

    def same_code(self) -> list[str]:
        """The head and the commits before it that hold the same entries, newest first."""
        found = []
        for commit in git("rev-list", "--first-parent", f"--max-count={MAX_COMMITS}", self.head, f"^{self.base}").split():
            if trees_at(commit, self.entries) != self.trees:
                break
            found.append(commit)
        return found


def exists(commit: str, path: str) -> bool:
    return bool(git("ls-tree", commit, "--", path).strip())


def trees_at(commit: str, entries: list[str]) -> dict[str, str]:
    trees = {}
    for entry in entries:
        line = git("ls-tree", commit, "--", f"frameworks/{entry}").split()
        trees[entry] = line[2] if len(line) > 2 else ""
    return trees


def fetch(number: int) -> tuple[dict, Change]:
    """The pull request as GitHub has it, and what it changes."""
    pull = gh(f"repos/{repo()}/pulls/{number}")
    git("fetch", "-q", "origin", "+refs/heads/main:refs/remotes/origin/main", f"+refs/pull/{number}/head:refs/arena/pr")
    return pull, Change(git("rev-parse", "refs/arena/pr").strip())


# ── markers ──────────────────────────────────────────────────────────────────────────────────

def marker(kind: str, data: dict) -> str:
    # "--" would end the HTML comment early; in JSON it only occurs inside a string
    return f"<!-- arena:{kind} {json.dumps(data, separators=(',', ':')).replace('--', '-' + chr(92) + 'u002d')} -->\n"


def markers(comments: list[dict], kind: str) -> list[dict]:
    """The data of every marker of a kind, newest first."""
    found = []
    for comment in comments:
        if (comment.get("user") or {}).get("login") != BOT:
            continue
        match = MARKER.match((comment.get("body") or "").replace("\r\n", "\n"))
        if match and match[1] == kind:
            try:
                found.append({**json.loads(match[2]), "url": comment.get("html_url", "")})
            except ValueError:
                pass
    return found[::-1]


# ── the checks of /submit ────────────────────────────────────────────────────────────────────

# one line of the table: ok, or what is in the way. A note says something without holding anything back.
OK, NOTE, MISSING = "✅", "ℹ️", "❌"


def merges(change: Change) -> bool:
    done = subprocess.run(["git", "merge-tree", "--write-tree", "origin/main", change.head], capture_output=True)
    if done.returncode not in (0, 1):
        raise RuntimeError(f"git merge-tree: {done.stderr.decode(errors='replace').strip()}")
    return done.returncode == 0


def validation(change: Change) -> dict | None:
    """The newest validation run of this code, with the names of the jobs that failed."""
    for commit in change.same_code():
        runs = gh(f"repos/{repo()}/actions/workflows/validate.yml/runs?event=pull_request&head_sha={commit}&per_page=20")["workflow_runs"]
        if not runs:
            continue
        run = max(runs, key=lambda r: r["run_number"])
        failed = []
        if run["status"] == "completed" and run["conclusion"] not in ("success", "action_required"):
            jobs = gh(f"repos/{repo()}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]
            failed = [j["name"] for j in jobs if j["conclusion"] not in ("success", "skipped")]
        return {"status": run["status"], "conclusion": run["conclusion"], "url": run["html_url"], "failed": failed}
    return None


def benchmarked(change: Change, comments: list[dict]) -> set[str]:
    """The entries with a finished benchmark of the code they have now; any test will do."""
    done = {e for m in markers(comments, "benchmark") for e, tree in m.get("trees", {}).items() if change.trees.get(e) == tree}
    # a results commit sits on the code it measured (this also covers runs from before the marker)
    for commit in change.same_code():
        email, _, subject = git("log", "-1", "--format=%ae%x00%s", commit).strip().partition("\0")
        if email == BOT_EMAIL and subject.startswith("Benchmark results: "):
            words = subject.split()
            done |= set(change.entries) if "frameworks" in words else {e for e in change.entries if e == words[2]}
    return done


def check_validation(run: dict | None, strict: bool) -> tuple[str, str]:
    if run is None:
        return MISSING, "No validation has run for the current code. Push a commit, or close and reopen the pull request, to start one."
    link = f"[validation]({run['url']})"
    if run["conclusion"] == "action_required":
        return MISSING, f"The {link} is waiting for a maintainer to approve it. Submit again once it has run."
    if run["status"] != "completed":
        return MISSING, f"The {link} is still running. Submit again once it is done."
    if run["conclusion"] == "success":
        return OK, f"The {link} passed."
    if run["conclusion"] in ("cancelled", "skipped", "stale"):
        return MISSING, f"The {link} did not finish. Run it again, or push a commit."
    failed = ", ".join(f"`{name}`" for name in run["failed"][:20]) + (" and more" if len(run["failed"]) > 20 else "")
    if strict:
        return MISSING, f"The {link} failed: {failed}."
    return NOTE, f"The {link} failed: {failed}. This does not hold back a change to several entries, but please say in a comment what you know about it."


def check_review(change: Change, comments: list[dict], strict: bool) -> tuple[str, str]:
    reviews = markers(comments, "review")
    current = next((r for r in reviews if r.get("trees") == change.trees), None)
    if current:
        link = f"[review]({current['url']})"
        if current.get("verdict") != "failed":
            remarks = " with remarks" if current.get("verdict") == "remarks" else ""
            requests = " It has a **request to the maintainers** about the classification." if current.get("requests") else ""
            return OK, f"The {link} passed{remarks}.{requests}"
        if strict:
            return MISSING, f"The {link} found something that needs work. Fix it, then comment `/review` again."
        return NOTE, f"The {link} found something that needs work."
    if not strict:
        return NOTE, "The current code was not reviewed, which is optional for a change to several entries."
    if reviews:
        return MISSING, "The entry changed since its last review. Comment `/review` to have the current code reviewed."
    return MISSING, "There is no review yet. Comment `/review` to get one."


def check_benchmark(change: Change, comments: list[dict], strict: bool) -> tuple[str, str]:
    missing = [e for e in change.entries if e not in benchmarked(change, comments)]
    if not missing:
        return OK, "The current code was benchmarked."
    if strict:
        return MISSING, f"There is no benchmark of the current code. Comment `/benchmark -f {missing[0]}`; add `-t <test>` to run only the tests your change affects."
    return NOTE, f"{len(missing)} of {len(change.entries)} entries have no benchmark of the current code, which is optional for a change to several entries."


def checks_for(pull: dict, change: Change, comments: list[dict]) -> list[tuple[str, str, str]]:
    strict = not change.multiple
    rows = []
    if pull.get("draft"):
        rows.append(("Draft", MISSING, "The pull request is a draft. Mark it as ready first."))
    rows.append(("Merge", OK, "Merges with `main`.") if merges(change)
                else ("Merge", MISSING, "Conflicts with `main`. Merge or rebase `main`, and push."))
    if change.entries:
        rows.append(("Validation", *check_validation(validation(change), strict)))
        rows.append(("Review", *check_review(change, comments, strict)))
        rows.append(("Benchmark", *check_benchmark(change, comments, strict)))
    if change.outside:
        listed = ", ".join(code(f) for f in change.outside[:10]) + (f" and {len(change.outside) - 10} more" if len(change.outside) > 10 else "")
        rows.append(("Other files", NOTE, f"The pull request also changes files outside its entries: {listed}."))
    return rows


NOT_FOR = "This pull request changes no entry (a directory in `frameworks/` with a `meta.json`), so there is nothing to {0}. The maintainers look at it as it is."


# below the first submission of a pull request, and not again when it is submitted once more
SUPPORT = (f"\nHttpArena is a community project, and its hardware and infrastructure cost money to run. "
           f"If you would like to support us, [here is how]({SITE}/sponsors/). Thank you! 💚\n")


def submit(number: int) -> None:
    pull, change = fetch(number)
    if pull["state"] != "open":
        return
    if not change.entries and not change.removed:
        post(number, NOT_FOR.format("submit"))
        return
    comments = comments_of(number)
    rows = checks_for(pull, change, comments)
    table = "| | Check | |\n|---|---|---|\n" + "".join(f"| {mark} | {name} | {cell(text)} |\n" for name, mark, text in rows)
    if any(mark == MISSING for _, mark, _ in rows):
        post(number, f"## Not submitted yet\n\n{table}\nComment `/submit` again when this is sorted out. If you are stuck, or think a check is wrong, "
                     "say so in a comment: the maintainers read along.")
        return
    gh(f"repos/{repo()}/issues/{number}/labels", "-X", "POST", body={"labels": [LABEL]})
    # GitHub refuses a request to the author
    gh(f"repos/{repo()}/pulls/{number}/requested_reviewers", "-X", "POST", body={"reviewers": [r for r in REVIEWERS if r != pull["user"]["login"]]})
    post(number, marker("submit", {"sha": change.head, "trees": change.trees})
         + f"## Submitted 🎉\n\n{table}\nThe pull request is labeled `{LABEL}`, and the maintainers are asked for their review. "
           "Changing the code of an entry takes the label away again, and you submit once more when you are done.\n"
         + ("" if markers(comments, "submit") else SUPPORT))


def sync(number: int) -> None:
    pull, change = fetch(number)
    if LABEL not in [label["name"] for label in pull["labels"]]:
        return
    submitted = markers(comments_of(number), "submit")
    # without a submission a maintainer set the label by hand, and it is theirs to remove
    if not submitted or submitted[0].get("trees") == change.trees:
        return
    gh(f"repos/{repo()}/issues/{number}/labels/{LABEL}", "-X", "DELETE")
    asked = [r["login"] for r in pull["requested_reviewers"] if r["login"] in REVIEWERS]
    if asked:
        gh(f"repos/{repo()}/pulls/{number}/requested_reviewers", "-X", "DELETE", body={"reviewers": asked})
    post(number, f"The code changed since this pull request was submitted, so `{LABEL}` is removed. Comment `/submit` again when it is ready.")


# ── the welcome comment ──────────────────────────────────────────────────────────────────────

def welcome_text(change: Change) -> str:
    if not change.entries:
        return "## Thanks for your pull request! 👋\n\nIt only removes entries, so there is nothing to benchmark or review. Comment `/submit` when it is ready for the maintainers.\n"
    if change.multiple:
        kind = (f"This pull request changes **{len(change.entries) + len(change.removed)} entries**, so submitting it is less strict: validation has to finish, "
                "but you do not have to fix entries that were broken before or that are not yours. Review and benchmarks are optional.")
        bench = "`/benchmark-multiple`"
    else:
        kind = ("To submit it, the current code has to pass validation and review, and needs at least one benchmark run "
                "(any test: pick what your change affects).")
        bench = f"`/benchmark -f {change.entries[0]}`"
    return f"""## Thanks for your pull request! 👋

You decide when it is ready for the maintainers. Until then, use these as often as you like. It is best to get the entry correct first, and then measure it:

| Step | How | What happens |
|---|---|---|
| **Validate** | runs on every push | Checks that the entry answers every test it subscribes to correctly |
| **Review** | `/review` | An agent checks the code against the [rules]({DOCS}/implementation-rules/) and posts what it found |
| **Benchmark** | {bench}, add `-t <test>` for a single test | Joins the [benchmark queue](https://http-arena-queue.genhttp.run/), then posts the results and commits them to this pull request |
| **Submit** | `/submit` | Checks that everything is in place and hands the pull request to the maintainers |

{kind}

The maintainers pick up submitted pull requests, so **don't forget `/submit`** when you are done. All commands and details: [Pull Requests]({DOCS}/pull-requests/). \
The rules for your own agent: `{SITE}/mcp`.
"""


def welcome(number: int) -> None:
    _, change = fetch(number)
    if change.entries or change.removed:
        post(number, welcome_text(change))


# ── the review ───────────────────────────────────────────────────────────────────────────────

def export(commit: str, paths: list[str], target: Path) -> None:
    """The files of a commit, written as plain files: a symlink becomes a file holding its target."""
    paths = [p for p in paths if exists(commit, p)]
    target.mkdir(parents=True, exist_ok=True)
    if not paths:
        return
    git_dir = git("rev-parse", "--absolute-git-dir").strip()
    index = target.parent / f".{target.name}.index"
    # the workflows check out scripts/ only, which must not apply here
    git("-c", "core.symlinks=false", "-c", "core.sparseCheckout=false", f"--git-dir={git_dir}", f"--work-tree={target.resolve()}", "checkout", "-q", commit, "--", *paths,
        env={"GIT_INDEX_FILE": str(index.resolve()), "GIT_LFS_SKIP_SMUDGE": "1"})
    index.unlink(missing_ok=True)


def siblings(change: Change) -> dict[str, list[dict]]:
    """Other directories with an entry's display_name: together they are one entry on the board."""
    def meta(commit, path):
        try:
            data = json.loads(git("show", f"{commit}:{path}"))
            return data if isinstance(data, dict) else {}
        except (ValueError, RuntimeError):
            return {}

    everyone = {}
    for path in git("ls-tree", "-r", "--name-only", change.head, "--", "frameworks/").splitlines():
        parts = path.split("/")
        if len(parts) == 3 and parts[2] == "meta.json":
            everyone[parts[1]] = meta(change.head, path)
    found = {}
    for entry in change.entries:
        name = everyone.get(entry, {}).get("display_name")
        found[entry] = [{"directory": d, "meta": m} for d, m in everyone.items() if d != entry and name and m.get("display_name") == name]
    return found


def bundle(number: int, target: Path) -> bool:
    """Writes what the agent reads; False when the pull request has no entry to review."""
    pull, change = fetch(number)
    if not change.entries:
        post(number, NOT_FOR.format("review"))
        return False
    comments = comments_of(number)
    shared = ["frameworks/_shared"]
    export(change.head, [f"frameworks/{e}" for e in change.entries] + shared, target / "pr")
    export(change.base, [f"frameworks/{e}" for e in change.entries] + shared, target / "main")
    context = target / "context"
    context.mkdir(parents=True, exist_ok=True)

    def write(name, text):
        (context / name).write_text(text, encoding="utf-8", newline="\n")

    write("pull-request.json", json.dumps({
        "number": number, "title": pull["title"], "author": pull["user"]["login"], "url": pull["html_url"], "head": change.head,
        "description": pull["body"] or "", "entries": change.entries, "new_entries": change.new, "removed_entries": change.removed,
        "files_outside_the_entries": change.outside}, indent=2, ensure_ascii=False))
    write("changes.diff", git("diff", "--no-ext-diff", "--no-textconv", change.base, change.head, "--", ".", ":(exclude)site/data", ":(exclude)site/static/logs"))
    write("siblings.json", json.dumps(siblings(change), indent=2, ensure_ascii=False))
    results = [c for c in comments if (c.get("user") or {}).get("login") == BOT and "## Benchmark Results" in (c.get("body") or "")[:20000]]
    # neither the validation nor a missing benchmark: /submit checks both, and a review usually comes before they are done
    if results:
        write("benchmarks.md", "\n\n---\n\n".join(f"Posted {c['created_at']}\n\n{c['body']}" for c in results[-3:]))
    # what comment() needs, kept apart from the files the agent is given
    (target.parent / "review-state.json").write_text(json.dumps({"sha": change.head, "trees": change.trees}), encoding="utf-8")
    return True


def code(text: str) -> str:
    return "`" + clean(str(text), 300).replace("`", "'") + "`"


def clean(text, limit: int = 1500) -> str:
    """A text by the agent, which read what the pull request's author wrote, made safe to post in a list or a table."""
    text = " ".join(str(text or "").split())
    if len(text) > limit:
        text = text[:limit].rsplit(" ", 1)[0] + "…"
    # a comment quoting a benchmark command would start a run, and a mention would notify somebody
    text = re.sub(r"/(?=(benchmark|spec|resilience|review|submit)\b)", "/\u200b", text)
    text = re.sub(r"@(?=[A-Za-z0-9])", "@\u200b", text)
    # HTML and images only matter outside of code
    parts = text.split("`")
    parts[::2] = [p.replace("<", "&lt;").replace("![", "!\\[") for p in parts[::2]]
    return "`".join(parts)


def cell(text: str) -> str:
    """In a table a pipe ends the cell, inside of code as well."""
    return text.replace("|", "\\|")


def rule_link(rule) -> str:
    rule = str(rule or "").strip()
    if re.fullmatch(re.escape(SITE) + r"/[A-Za-z0-9/_.#-]*", rule):
        return f" ([rule]({rule}))"
    return f" ({code(rule)})" if rule else ""


KINDS = {"violation": "🛑 **Violation**", "bug": "🐛 **Bug**", "note": "💬 **Note**"}


def verdict_of(review: dict) -> str:
    """failed, remarks or passed - from the findings, so the verdict cannot say something else than they do."""
    findings = [f for e in review["entries"] for f in e["findings"]]
    if any(f["kind"] == "violation" and not f["follow_up"] for f in findings):
        return "failed"
    return "remarks" if findings or requests_of(review) else "passed"


def requests_of(review: dict) -> list[tuple[str, dict]]:
    return [(e["entry"], c) for e in review["entries"] for c in e["classification"]]


TITLES = {"failed": "❌ Review: needs work", "remarks": "✅ Review: passed, with remarks", "passed": "✅ Review: passed"}


def open_checks(review: dict) -> list[str]:
    """What the agent could not settle and a check it failed, unless a finding or a request already says it."""
    found = []
    for e in review["entries"]:
        named = {c for item in e["findings"] + e["classification"] for c in item["checks"]}
        found += [f"{code(c['check'])} ({clean(e['entry'], 64)}): {clean(c['evidence'], 250)}" for c in e["checks"]
                  if c["result"] in ("open", "fail") and c["check"] not in named]
    return found


def finding_line(f: dict) -> str:
    # what is on main already is for another pull request, so its fix stays in the artifact
    fix = f" → {clean(f['resolution'], 250)}" if f["resolution"] and not f["follow_up"] else ""
    return f"- {KINDS[f['kind']]} at {code(f['location'])}: {clean(f['problem'], 450)}{fix}{rule_link(f['rule'])}\n"


def review_text(review: dict, state: dict, run_url: str) -> str:
    """What somebody has to act on or decide. What the agent found to be fine stays in its answer, the review-result artifact."""
    verdict = verdict_of(review)
    requests = requests_of(review)
    out = [marker("review", {"verdict": verdict, "requests": len(requests), "sha": state["sha"], "trees": state["trees"]}),
           f"## {TITLES[verdict]}\n\n{clean(review['summary'], 300)}\n"]
    if requests:
        out.append("\n**🏷️ Request to the maintainers: classification** (does not fail the review)\n\n")
        out += [f"- `{clean(entry, 64)}`, **{clean(c['aspect'], 40)}**: declared {code(c['declared'])}, looks like {code(c['assessed'])}. {clean(c['reason'], 300)}\n" for entry, c in requests]
    several = len(review["entries"]) > 1
    order = list(KINDS)
    later = []
    for entry in review["entries"]:
        findings = sorted(entry["findings"], key=lambda f: order.index(f["kind"]))
        for follow_up, target in ((False, out), (True, later)):
            lines = [finding_line(f) for f in findings if f["follow_up"] == follow_up]
            if lines:
                target += [f"\n**`{clean(entry['entry'], 64)}`**\n\n" if several else "\n", *lines]
    if later:
        count = sum(f["follow_up"] for e in review["entries"] for f in e["findings"])
        out += [f"\n<details><summary>Already on <code>main</code>, does not hold this back ({count})</summary>\n", *later, "\n</details>\n"]
    unsettled = open_checks(review)
    if unsettled:
        out.append(f"\n<details><summary>Checks left open or failed without a finding ({len(unsettled)})</summary>\n\n" + "".join(f"- {line}\n" for line in unsettled) + "\n</details>\n")
    after = "Fix the violations and comment `/review` again." if verdict == "failed" else "Next, benchmark it if you have not yet, then comment `/submit`."
    foot = (f"\n---\n{after} Automated review of `{state['sha'][:9]}` against the [review checks]({DOCS}/review-checks/) ([log]({run_url})). It can be wrong: "
            "if you disagree, say so in a comment. The maintainers have the last word.\n")
    body = "".join(out)
    if len(body) > MAX_COMMENT:
        body = body[:MAX_COMMENT].rsplit("\n", 1)[0] + "\n\n</details>\n\n… (shortened)\n"
    return body + foot


def read_review(path: Path, schema: dict, entries: list[str]) -> dict:
    """The agent's answer, or a ValueError saying why it is none."""
    answer = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(answer, dict) or answer.get("is_error"):
        raise ValueError("the agent ended with an error")
    review = answer.get("structured_output")
    conforms(review, schema, "review")
    if not review["complete"]:
        raise ValueError("the agent could not complete the review: " + review["summary"])
    missing = set(entries) - {e["entry"] for e in review["entries"]}
    if missing:
        raise ValueError("the agent did not review " + ", ".join(sorted(missing)))
    return review


def conforms(value, schema: dict, where: str) -> None:
    """The part of JSON Schema docker/review/schema.json uses."""
    types = {"object": dict, "array": list, "string": str, "boolean": bool}
    if not isinstance(value, types[schema["type"]]):
        raise ValueError(f"{where} is not of type {schema['type']}")
    if "enum" in schema and value not in schema["enum"]:
        raise ValueError(f"{where} is none of {schema['enum']}")
    for key in schema.get("required", []):
        if key not in value:
            raise ValueError(f"{where} has no {key}")
    for key, inner in schema.get("properties", {}).items():
        if key in value:
            conforms(value[key], inner, f"{where}.{key}")
    if schema["type"] == "array":
        for i, item in enumerate(value):
            conforms(item, schema["items"], f"{where}[{i}]")


def comment(number: int, result: Path, state_file: Path, run_url: str) -> None:
    schema = json.loads((Path(__file__).resolve().parents[1] / "docker/review/schema.json").read_text(encoding="utf-8"))
    state = json.loads(state_file.read_text(encoding="utf-8"))
    try:
        review = read_review(result, schema, list(state["trees"]))
    except (OSError, ValueError) as problem:
        print(f"::error::No review: {problem}")
        post(number, f"⚠️ The review could not be completed ([log]({run_url})). This says nothing about your code. "
                     "Please comment `/review` to try again, and tell the maintainers if it keeps failing.")
        sys.exit(1)
    post(number, review_text(review, state, run_url))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("welcome", "sync", "submit"):
        commands.add_parser(name)
    commands.add_parser("bundle").add_argument("target", type=Path)
    posting = commands.add_parser("comment")
    posting.add_argument("result", type=Path)
    posting.add_argument("state", type=Path)
    posting.add_argument("--run-url", required=True)
    args = parser.parse_args()
    number = int(os.environ["PR_NUMBER"])
    if args.command == "bundle":
        found = bundle(number, args.target)
        if os.environ.get("GITHUB_OUTPUT"):
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
                out.write(f"review={'true' if found else 'false'}\n")
    elif args.command == "comment":
        comment(number, args.result, args.state, args.run_url)
    else:
        {"welcome": welcome, "sync": sync, "submit": submit}[args.command](number)


if __name__ == "__main__":
    main()
