---
title: Every Entry
seo_title: "Rules for Every Entry"
description: "The rules every HttpArena entry follows, whatever its type and mode: pinned sources, the mounted inputs, responses computed per request, and every request treated the same."
weight: 0
rules: all
---

These rules bind every entry: frameworks in either mode, engines and infrastructure. The type and mode pages add to them; none of them takes one away. A profile can add rules of its own, in the box at the top of its Implementation Guidelines.

## Build from pinned sources

Nothing the image is built from is unpinned: the framework, every library and every image name a version, a lockfile, a tag or a commit, never a branch or `latest`, so that building it again measures the same code.

- The framework and every library the entry uses are pinned, the libraries they pull in included: an exact version in the manifest, a version range with the lockfile committed beside it, a constraints file, or a git tag or full commit hash.
- A branch (`main`, `master`, a release branch), a git clone without a ref, `latest`, and a range such as `^1.8`, `~2` or `*` with no lockfile are not pinned.
- Base images, and the images a compose file runs, name a version: a tag that tracks a release line, such as `node:22-slim`, `golang:1.23` or `rust:1`, is enough. A tag that names no version - `latest`, `stable`, `nightly`, `edge` - is not. A pre-release version is only for entries [Standard's release rule](/docs/add-framework/implementation-rules/frameworks/standard/#released-versions-used-as-released) does not bind: tuned, engine and infrastructure.
- What the distribution's package manager installs (`apt`, `apk`, `dnf`) - system libraries, build tools, a compiler toolchain - is pinned by the base image's version and needs none of its own. The framework or server the entry measures is named with its version even there.

A pin moves only in a pull request, where the review reads what the new version changed.

## The entry's code is in the repository

The code written for the benchmark - routes, handlers, templates, configuration, build scripts - lives in the entry's directory under `frameworks/`. The Dockerfile fetches the framework and its libraries, pinned, never copied into the entry's directory; and it never fetches the entry's own code from somewhere else, because code that is not in the pull request cannot be reviewed. A `build.sh` beside the Dockerfile runs on the benchmark host, so it does nothing but build the image.

## Pass validation on every subscribed profile

`tests` in `meta.json` lists only profiles the entry passes [validation](/docs/running-locally/scripts/validate/) on, and the pull request's validation check passes. An entry whose `enabled` is `false` is left out of the runs over every entry. A pull request that changes an entry does not change the validation scripts or the harness, and passing validation is not proof of following the rules: review reads the code.

## Read the inputs from the mounts

The benchmark's inputs come from the runner at run time, never from the image: the dataset, the static files and the certificates from their mounts, and the database at `DATABASE_URL`.

- `/data/dataset.json` is read from the mount when the server starts. It is not copied into the image or written into the source.
- `/data/static/` is served from the mount. The [static file rules](/docs/add-framework/implementation-rules/static-files/) say what may sit in memory.
- Every TLS listener serves `/certs/server.crt` with `/certs/server.key` - except the [TLS check](/docs/test-profiles/h1/tls/validation/)'s listener on port 9000: the same server and TLS stack, reading `/certs-tls`, and reloading it where the check needs. A certificate generated at build or start, or baked into the image, is not that certificate, and a cheaper key type is not the benchmark's handshake.
- The database is the one at `DATABASE_URL`, with no more than `DATABASE_MAX_CONN` connections open to it.

## Compute every response

Each response is computed for its own request: nothing pre-computed or kept from another request answers it, whether a whole response, its body, or a serialized or compressed piece of one - an item of the dataset written out as JSON, say. The handler runs, reads what the request asks for, and builds the answer: no response is prepared at build or at start, and none is kept or shared, between requests in turn or between requests in flight at the same time. Each request is parsed from its own bytes, too: nothing parsed for an earlier request stands in for a later one because their bytes matched. The header tables of HTTP/2 and HTTP/3 are the protocol's own, not such a cache.

These are not kept answers, and are allowed:

- what every response carries whatever the request: the `Date` header, refreshed at most once a second, and constant header bytes
- the dataset parsed into memory at start as values, not as serialized text, and a database connection pool
- on the static profiles, a file's headers - its type, length and validators - kept with its cached contents, following the disk like them
- buffers and objects reused once they have been cleared

The exceptions are named where they apply. On the static profiles, file contents may sit in memory as the [static file rules](/docs/add-framework/implementation-rules/static-files/) allow. Production Stack's cache-aside keeps items and users, as rows or as their JSON, under that profile's rules. On the database profiles every request queries the database.

## Treat every request the same

The server answers a request the same way whoever sends it: nothing recognizes the load generator, the validation suite, the benchmark's own requests or the profile being run - by User-Agent, header order, exact bytes, connection counts, timing, the ports in use, the container's limits or an environment variable - to take a path that other requests of the same kind would not get. Requests of the same kind have the same method and route, and a body of the same kind.

Optimizing for a kind of request is fine: a faster path for a `GET` without a body serves every such `GET`. What is not allowed is a path keyed on the benchmark: its templates, its clients, or the fact that it is running. The server also behaves the same under validation and under load: nothing skips parsing, validation or part of a response when the traffic is heavy.

Sizing workers, tables, pools or heaps in proportion to the CPUs, file descriptors and memory the container gets is adapting to the environment, not recognizing the profile, and so is starting a database client because `DATABASE_URL` is set. Switching to a different setup because a limit is present - or because it is large or small - is recognizing the profile.

## Keep request logging off

An entry writes no log line per request: a run sends millions of requests, and their logs would flood the storage of the benchmark host. Switching request or access logs off at run time is expected in every type and mode and needs no documentation or justification. Messages at startup and on errors are fine.

## Declare what the entry is

`meta.json` describes the entry as it is, and the entry's README says where it departs from the documented way of the framework or server it is built on: settings other than the defaults, CPU pinning or affinity, and any patch to the framework. `meta.json` gives its `type`, its framework `mode`, its `completeness`, and the `language` and `engine` it runs on. The departures are proposed in the pull request with a sentence of justification each, and a review may change them. A disagreement is settled before the entry merges. See [meta.json](/docs/add-framework/meta-json/) for the fields and [Implementation Rules](/docs/add-framework/implementation-rules/) for what each type and mode means.
