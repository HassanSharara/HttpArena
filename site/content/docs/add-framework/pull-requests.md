---
title: Pull Requests
seo_title: "HttpArena Pull Requests: validate, review, benchmark, submit"
description: "What happens to a pull request that adds or changes an entry: validation on every push, reviews and benchmarks when you ask for them, and /submit to hand it to the maintainers."
weight: 6
---

You decide when your pull request is ready. Validation runs by itself; reviews and benchmarks run when you ask for them in a comment, as often as you need them. The order below is the one we recommend: get the entry correct first, then measure it. When you are done, you submit the pull request, and the maintainers pick it up.

| Step | Comment | What it does |
|------|---------|--------------|
| [Validate](#validate) | none, runs on every push | Checks that the entry answers every test it subscribes to correctly |
| [Review](#review) | `/review` | An agent checks the code against the rules and posts what it found |
| [Benchmark](#benchmark) | `/benchmark -f <entry>` | Measures the entry, posts the results and commits them to the pull request |
| [Submit](#submit) | `/submit` | Checks that everything is in place and hands the pull request to the maintainers |

A command goes at the start of a comment of its own.

## Validate

Every push that changes an entry runs the validation suite for it. You can run the same suite on your machine with `./scripts/validate.sh <entry>`; see [Running Locally](/docs/running-locally/).

## Review

`/review` has an agent read your entry, the change, and the framework at the version you pin, and check them against the [implementation rules](../implementation-rules/) and those of each profile. It only reads the code and never builds or runs it. The log of its run, under the repository's Actions, shows what it is doing meanwhile. The result is a comment with one of these outcomes:

- **Needs work**: it found a violation of a rule. Fix it and ask for another review.
- **Passed, with remarks**: nothing stands in the way, but there are bugs, notes, or a request to the maintainers to look at the entry's type, tier, mode or completeness.
- **Passed**: it found nothing.

The agent can be wrong. If you disagree with a finding, say so in a comment: the maintainers have the last word. [Reviewing an Entry](../reviewing/) describes the checks, and how to run them with an agent of your own before you open the pull request.

## Benchmark

`/benchmark -f <entry>` runs every test the entry subscribes to, and `-t <test>` only the ones you name. The run joins the [benchmark queue](../benchmark-queue/), which has all commands and explains when a run starts and where its results go.

## Submit

`/submit` checks the pull request and answers with a table of what is in place and what is missing. When nothing is missing, the pull request gets the label `submitted`, and the maintainers are asked for their review. Nobody is asked before that, so take the time you need.

| | One entry | Two or more entries |
|---|---|---|
| Merges with `main` | required | required |
| Validation | has to pass | has to finish; failures are listed |
| Review | has to pass | optional |
| Benchmark | at least one run, of any test | optional |

A pull request that touches several entries, such as an update of a runtime they share, does not make you responsible for entries that were already broken.

Validation, review and benchmark count for the code they saw. When you change an entry afterwards, they have to run again, and a pull request you already submitted loses its label and the request for a review until you submit it again. Merging `main` or the commits with your benchmark results do not count as a change.
