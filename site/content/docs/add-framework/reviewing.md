---
title: Reviewing an Entry
seo_title: "Reviewing an Entry Pull Request"
description: "How a pull request that adds or changes an entry is reviewed: what is read, the order of the checks, the signs worth a closer look, and how findings are written. Authors can run the same checks first."
weight: 8
---

Every pull request that adds or changes an entry is reviewed against the [implementation rules](/docs/add-framework/implementation-rules/) and the rules of each profile it subscribes to. Maintainers review, and so do agents working for them; authors can run the same checks before they open one. Agents read the rules through the review server at `https://http-arena.com/mcp` (see [With an agent](#with-an-agent)).

A review ends in one of four outcomes for each violation it finds: the code changes, the entry moves to the mode or type whose rules allow what it does, the subscription to the profile is dropped, or the problem is recorded as a follow-up because the pull request did not cause it.

## What a review reads

- **The whole entry, not only the diff.** A change can switch on code that was already there.
- **Everything the Dockerfile builds from, at the pinned version.** The framework's own source decides much of what the entry does: a response cache, a benchmark build mode or a fast lane for the benchmark's routes can sit in the framework rather than in the handler. When a pull request moves a pin, the review reads what changed between the two versions.
- **`meta.json`**: the type, mode, completeness, tests and spec suites it declares.
- **`build.sh`**, where there is one: it runs on the benchmark host, so it does nothing but build the image.
- **The checks on the pull request**: validation, and the results of any benchmark run, which can show what the code does not.

## The checks, in order

1. **What the entry is.** Its type (framework, engine or infrastructure), its tier if it is a framework, its mode, and its completeness - against what the code shows, and the tier against the evidence the pull request gives. A misdeclared entry is reviewed against the wrong rules, so this comes first.
2. **How it is built.** Pinned sources, the entry's code in the repository, and for framework entries in Standard mode, released versions, the framework as released and production build settings. A tuned entry's code is the code a standard one would have: only its configuration, build and versions differ.
3. **Every subscribed profile.** The profile's contract, and the rule in its box for this entry's type and mode.
4. **The rules for every entry.** The mounted inputs, every response computed for its request, and every request treated the same.
5. **The numbers.** Whether the results fit the code.

## Signs worth a closer look

None of these is a violation on its own; each is a reason to read the code behind it.

- A result far above entries built the same way, or a jump in one profile that the change does not explain.
- Bytes per response that do not fit the profile. A real `async-db` answer is about 4 KB with its headers; one of about 130 bytes is the empty fallback a failing query falls back to, still answered with a 200.
- A TLS profile an order of magnitude below its plaintext counterpart: a listener added by hand often runs on one thread.
- A database pool sized per worker as `DATABASE_MAX_CONN` divided by the CPU count: on a worker pinned to one CPU that count is 1, so every worker's pool asks for 256, and together they ask for far more than Postgres allows.
- Answers a load generator counts as served without checking them: responses that are not 2xx in a run's results, gRPC calls ended with an error status, WebSocket echoes split into several frames.
- A setting whose default is off, a framework release published the same day as the pull request, or documentation that only describes the setting instead of recommending it for production.
- Files from `/data` read into maps or buffers at start, a static handler written in the entry, or response bytes built as strings (`"HTTP/1.1 200 OK\r\n..."`) in a framework entry.
- Code that reads `User-Agent`, counts requests, or compares a request with a constant body.
- A library that is younger than the entry, or whose only users are the framework and the entry.

## Writing findings

Each finding names:

- **the rule**, as a link to its section on this site
- **where**: the file and line, or the framework file at the pinned version
- **what the code does**, in a sentence
- **what resolves it**: the change, or the mode or type where it is allowed

A finding is one of these:

- **Violation**: breaks a rule as written, or the profile's contract. It has to change before merge.
- **Reclassify**: the code is fine, but only in another mode or type, so `meta.json` changes. This is a request to the maintainers, who decide it with the author.
- **Bug**: breaks no rule, but costs the entry its own numbers - a listener on one thread, a pool too small. A bug does not block a merge.
- **Note**: anything else worth saying. Notes never block a merge.

A problem that is already on `main` and that the pull request neither adds nor touches is reported as a **follow-up**, marked after its kind (`Violation, follow-up`), and does not hold the pull request back. When a rule's text leaves a case open, the review says so rather than deciding it: the rule is changed first, and the entries follow.

The pull request's commands run on any comment that contains one, and the benchmark command is found anywhere in a comment - inside the gRPC path `benchmark.BenchmarkService/GetSum` or the database URL too, when they are written with the slash in front. A review that mentions a benchmark run describes it in words and never writes the command, and quotes those two without their leading slash.

## With an agent

Comment `/review` on a pull request that changes an entry, and an agent reviews it by this page and posts its findings. Only a violation that is no follow-up fails that review; a reclassification is put to the maintainers as a request. See [Pull Requests](../pull-requests/). Authors can also run the checks with an agent of their own, before they open one.

The rules on this site are served to agents over the Model Context Protocol at `https://http-arena.com/mcp`. With Claude Code:

```bash
claude mcp add --transport http http-arena https://http-arena.com/mcp
```

The server reads the rules from these pages as they were last published, so what an agent applies is what an author reads here. Its tools:

| Tool | When | Answers with |
|------|------|--------------|
| `review_guide` | First, once | This page: what a review reads, the checks in order, and how findings are written |
| `entry_rules` | Once per entry | The checklist: given the entry's `meta.json`, the problems in the file, what else to check, a line for every rule that binds the entry under its page's link, its line of each profile's box, and a verdict template |
| `rule` | To settle or cite a check | One rule in full, by the id or link the checklist gives it, a whole page, a profile's box, or a section of a profile's pages |
| `profile` | Only for a contract in doubt, or code the pull request changes | One profile's rules by type and mode, its contract, and the names of its validation checks |
| `search_rules` | For a pattern no rule of the checklist covers | A line for each rule, box line and profile section that holds every word, the rules that bind first; where none does, those that hold most of the words |
