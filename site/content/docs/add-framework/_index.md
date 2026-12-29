---
title: Add a Framework
seo_title: "Add a Framework to HttpArena"
description: "Submit a framework to HttpArena: create a Dockerfile, declare metadata, implement the required endpoints, and open a pull request."
weight: 1
---

Adding a framework to HttpArena takes a few steps: create a Dockerfile, add metadata, implement the required endpoints, and open a PR.

{{< cards >}}
  {{< card link="directory-structure" title="Directory Structure" subtitle="How to organize your framework's files - Dockerfile, meta.json, and source code." icon="folder" >}}
  {{< card link="/docs/test-profiles" title="Test Profiles" subtitle="All HTTP endpoints your framework must implement, organized by test profile." icon="code" >}}
  {{< card link="meta-json" title="meta.json" subtitle="Framework metadata - display name, language, type, and which tests to participate in." icon="document-text" >}}
  {{< card link="implementation-rules" title="Implementation Rules" subtitle="Rules for keeping benchmarks realistic - use framework APIs, production settings only, standard libraries." icon="shield-check" >}}
  {{< card link="pull-requests" title="Pull Requests" subtitle="From opening a pull request to its merge: validation, benchmarks, the review, and /submit when you are done." icon="flag" >}}
  {{< card link="benchmark-queue" title="Benchmark Queue" subtitle="How a run asked for on your pull request is approved, queued and ordered, and when it starts." icon="clock" >}}
  {{< card link="reviewing" title="Reviewing an Entry" subtitle="How a pull request is reviewed, the signs worth a closer look, and the review server agents use at http-arena.com/mcp." icon="clipboard-check" >}}
  {{< card link="review-checks" title="Review Checks" subtitle="The checks a review goes through, one by one: what passes, what fails and where to look. Go through them before you open a pull request." icon="clipboard-check" >}}
  {{< card link="badges" title="README Badge" subtitle="Publish your entry's rank in your own README - one live badge per protocol family." icon="badge-check" >}}
{{< /cards >}}
