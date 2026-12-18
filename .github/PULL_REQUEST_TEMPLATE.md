## Description



---

**Rules**: entries are reviewed against the [implementation rules](https://http-arena.com/docs/add-framework/implementation-rules/) and each subscribed profile's rules; [Reviewing an Entry](https://http-arena.com/docs/add-framework/reviewing/) lists the checks. Agents read the same rules at `https://http-arena.com/mcp`.

---

**PR Commands** — comment on this PR; the run joins the [benchmark queue](https://http-arena-queue.genhttp.run/) at once, and a reply says when it should start. Every run saves its results: they are committed to this PR (from a fork, see below) and reach the leaderboard when it merges.

| Command | Description |
|---------|-------------|
| `/benchmark -f <framework>` | Run every test the framework subscribes to |
| `/benchmark -f <framework> -t <test>` | Run one test only |
| `/benchmark -f <framework> -t <t1>,<t2>,...` | Run several tests in one job: one results commit, untouched tests keep their numbers |
| `/benchmark -f <framework> --compare <other>` | Measure the deltas against another framework instead of this one |
| `/benchmark-multiple -f <fw1>,<fw2>,...` | Benchmark several frameworks in one run — takes `-t` too; the results land in a single commit |
| `/benchmark-multiple` | No `-f` needed: benchmark every framework the PR touches |
| `/benchmark-test -t <test>` | Benchmark **all** enabled frameworks subscribed to `<test>` |
| `/spec -f <framework>` | Run the protocol-compliance suites the framework lists in `spec` in its `meta.json`, and save the scores to `site/data/spec/` |
| `/resilience -f <framework>` | Run the resilience suite and save the verdicts to `site/data/resilience/` |

For `/benchmark`, always specify `-f <framework>`; the flags combine in any order. Results come back as a comment with a per-profile table of RPS, p99, CPU and memory — one table per framework on multi runs. A run measures this branch merged with `main` (main's harness and data), so a branch that cannot merge `main` automatically has to be rebased first; only the results are committed to this branch, never the merge. On a fork, keep *Allow edits from maintainers* on, and the results are committed to this branch. Without it, and always from an organization's fork, where GitHub does not offer it, they go to the branch `results/pr-<number>` of this repository instead, with a pull request of its own that is merged after this one; each run adds to it, and its comment here says where. The queue runs one job at a time, in a fair order (see its page); a new request for the same run replaces the older one still waiting. For multi-framework PRs (dependency bumps, same-language refactors) prefer `/benchmark-multiple`, which runs everything in a single job and commits all results together, so no run overwrites another. `--compare` works on single-framework runs only.

A `/benchmark` without `-t` also runs the compliance suites, and saves their scores with the results. `/spec` runs the suites alone; without `-f` it runs them for every framework the PR touches. See [Compliance](https://http-arena.com/docs/test-profiles/compliance/).

**What the deltas are measured against.** By default, this framework's own results published on `main` - answering *"did this change help?"*. When you are tuning a variant or a successor entry, `--compare` re-bases them on another entry instead:

```
/benchmark -f genhttp --compare genhttp-kestrel
```

The reply states which baseline it used, and profiles the other framework does not run show `n/a` rather than a delta.

---

<details>
<summary><strong>Run benchmarks locally</strong></summary>

You can validate and benchmark your framework locally with the lite script — no CPU pinning, fixed connection counts, all load generators run in Docker.

```bash
./scripts/validate.sh <framework>
./scripts/benchmark-lite.sh <framework> baseline
./scripts/benchmark-lite.sh --load-threads 4 <framework>
```

**Requirements:** Docker Engine on Linux. Load generators (gcannon, h2load, h2load-h3, wrk) are built as self-contained Docker images on first run.

</details>
