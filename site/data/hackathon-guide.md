## Schedule

Every time here is UTC.

| When | What |
|---|---|
| Until {{start_at}} | The [poll](https://polls.genhttp.run/p/jb4uv7fqdp) picks the one language every entry is written in. |
| {{start_at}} to {{deadline}} | Build your entry. Open its pull request whenever you like, push as often as you like, and ask the bench host for runs. |
| {{deadline}} | The pull requests are merged, commits pushed later don't count, and the final run starts. |
| {{results}} | The results are on [the hackathon page](/hackathon/). |

## Rules

- **One language.** Every entry is written in the language the poll picks: {{language}}. Within it, anything goes: your own parser, a library, a framework.
- **One folder.** An entry is a folder, `frameworks/<name>/`, with a Dockerfile whose image runs the server on port 8080, and a `meta.json` that lists `htcpcp` in its tests.
- **Every answer is computed.** Each response is computed for its request, nothing is cached, and the benchmark's requests are treated like any others. The [rules for every entry](/docs/add-framework/implementation-rules/all-entries/) apply.
- **Pull requests until the deadline.** Open yours any time until {{deadline}}, with *Allow edits from maintainers* ticked. Commits pushed later don't count.
- **Hidden code is allowed.** A pull request is public, and so is the code in it. To keep yours to yourself until the end, send it compiled: a Dockerfile that starts `FROM` a public linux/amd64 image of yours, pinned by digest. The digest ties the image to a commit, so an image pushed after the deadline doesn't count either.
- **The source is public by {{results}}.** A compiled entry makes its source public by then (a link in the pull request is enough), so anyone can check the language and the rules. An entry whose source isn't public by then isn't ranked.
- **Validation decides.** An entry that fails validation isn't ranked.

## The test

[RFC 2324](https://www.rfc-editor.org/rfc/rfc2324), the Hyper Text Coffee Pot Control Protocol, is the April Fools' RFC of 1998 that gave the web `418 I'm a teapot`. Your server is the coffee pot, on port 8080. Every request brews:

```http
BREW /pot-3 HTTP/1.1
Host: localhost:8080
Content-Type: message/coffeepot
Accept-Additions: Skim;q=0.5, Whisky, Vanilla;q=0.8
Content-Length: 5

start
```

```http
HTTP/1.1 200 OK
Content-Type: text/plain
Safe: no
Content-Length: 21

Whisky, Vanilla, Skim
```

- **Method:** `BREW` or `POST`. The RFC says a pot MUST accept both, equivalently.
- **Content type:** `message/coffeepot` or `application/coffee-pot-command`. The RFC requires the first in section 4 and names the second in section 2.1.1, so a pot accepts both.
- **Body:** `start` or `stop`.
- **Target:** `/pot-N`, or a coffee URI in absolute form, `<scheme>://localhost:8080/pot-N`, where the scheme is any of the RFC's 23 words for coffee, listed below.
- **The teapot:** `pot-0` is a teapot. Every request to it gets `418 I'm a teapot`, with the body `short and stout`, whatever else it asks for.
- **Additions:** `Accept-Additions` lists what goes in the cup, each with an optional `;q=` weight from 0 to 1 (1 when left out), with optional spaces around `,` and `;`. A name that isn't on the menu gets `406 Not Acceptable`, with the menu as the body.
- **The coffee:** anything else gets `200 OK`. For `start`, the body is the additions with a q above 0, highest q first, equal weights in the order they were asked for, joined by `, `. With no additions, the body is `black`. For `stop`, the body is `stopped`.
- **Safe:** every `200` carries a `Safe` header: `no` when the additions include alcohol with a q above 0, otherwise `if-user-awake`.

Every body is `text/plain`.

### The menu

The RFC's menu, in its order, is the body of every 406, joined by `, `:

```text
Cream, Half-and-half, Whole-milk, Part-Skim, Skim, Non-Dairy, Vanilla, Almond, Raspberry, Chocolate, Whisky, Rum, Kahlua, Aquavit
```

`Whisky`, `Rum`, `Kahlua` and `Aquavit` are the alcohol. Sugar isn't on the menu: the RFC mentions sweeteners but never names one.

### The coffee schemes

The 23 schemes, byte for byte as section 3 of the RFC writes them, mistakes included: `caf%C3%E8` isn't valid UTF-8, and `%4Baffee` isn't a valid URI scheme. The RFC encoded the K on purpose, since "capitalization is important for German".

```text
koffie
q%C3%A6hv%C3%A6
%D9%82%D9%87%D9%88%D8%A9
akeita
koffee
kahva
kafe
caf%C3%E8
%E5%92%96%E5%95%A1
kava
k%C3%A1va
kaffe
coffee
kafo
kohv
kahvi
%4Baffee
%CE%BA%CE%B1%CF%86%CE%AD
%E0%A4%95%E0%A5%8C%E0%A4%AB%E0%A5%80
%E3%82%B3%E3%83%BC%E3%83%92%E3%83%BC
%EC%BB%A4%ED%94%BC
%D0%BA%D0%BE%D1%84%D0%B5
%E0%B8%81%E0%B8%B2%E0%B9%81%E0%B8%9F
```

### The load

The load generator, gcannon, sends 256 different requests over 4,096 keep-alive connections, 25 requests to a connection, with the pots and the weights drawn again for every request. A quarter of them go to the teapot or ask for something off the menu, and those count too: requests per second is every right answer, whatever its status.

## Build an entry

Fork [http-arena/HttpArena](https://github.com/http-arena/HttpArena) on GitHub, and clone your fork:

```bash
git clone https://github.com/YOUR-NAME/HttpArena.git
cd HttpArena
```

An entry is a folder under `frameworks/`, named after it, like `frameworks/my-teapot/`. It holds:

- `meta.json`: the entry's name, its language, and `htcpcp` as its one test.
- `Dockerfile`: builds the server and runs it, answering on port 8080. The container runs with host networking.
- The server's source, unless you send it compiled.

`frameworks/my-teapot/meta.json`:

```json
{
  "display_name": "my-teapot",
  "language": "{{language_meta}}",
  "description": "An HTCPCP coffee pot for the December Hackathon",
  "enabled": true,
  "tests": ["htcpcp"],
  "maintainers": ["your-github-username"]
}
```

`frameworks/my-teapot/Dockerfile`, in the shape most entries take:

```dockerfile
# build the server with your language's tools...
FROM <your language's build image> AS build
WORKDIR /src
COPY . .
RUN <your build command>

# ...and run it: it answers on port 8080
FROM <a slim runtime image>
COPY --from=build /src/<your server> /pot
CMD ["/pot"]
```

To keep your code to yourself until the end, build and push the image yourself, public and for linux/amd64, and pin it by digest. The Dockerfile is then one line:

```dockerfile
FROM ghcr.io/you/teapot@sha256:<the digest docker push printed>
```

## Test locally

```bash
./scripts/validate.sh my-teapot
```

It builds the image, starts it, and checks it against every rule: the rules one by one, all 23 coffee schemes, then 400 random requests. Every answer's status, `Content-Type`, `Safe` and body must be right. A pot that passes ends with `PASS: my-teapot answers HTCPCP by the rules`, and the script exits 0. It needs Docker, Python 3 and curl. Every pull request runs the same check.

The rules it checks one by one: BREW, and POST answered alike; both content types; no `Accept-Additions` (black); `stop`; `q=0` left out; alcohol at `q=0` is safe; equal weights keep their order; spaces around `,` and `;`; a name off the menu, and sugar (406); `pot-0` (418); the teapot before the menu; a coffee URI that names the teapot.

```bash
HK_CONNS=256 ./scripts/benchmark.sh my-teapot
```

It measures the entry the way the bench host does, over 256 connections instead of 4,096 (`HK_CONNS`): a quick validation, a warm-up, then three runs of 10 seconds, the best one kept. It needs Linux and [gcannon](https://gcannon.org). It tunes the machine's network settings first, with sudo; `SKIP_TUNE=true` in front of it leaves them alone.

## Submit

```bash
git switch -c my-teapot
git add frameworks/my-teapot
git commit -m "my-teapot: an HTCPCP pot for the December Hackathon"
git push -u origin my-teapot
```

Then open a pull request from your fork to `http-arena/HttpArena`, and tick *Allow edits from maintainers*. Validation runs on it. Comment `/benchmark -f my-teapot` on the pull request for a run on the bench host; the numbers come back as a comment. Push and ask for runs as often as you like until {{deadline}}: commits pushed later don't count.

## Ranking

At {{deadline_time}} on {{deadline_day}} the pull requests are merged, and every entry is benchmarked again, back to back on the same machine: the bench host every HttpArena result comes from, an AMD Ryzen Threadripper PRO 3995WX with 64 cores. The entry gets 16 of them, with their 32 hardware threads (`0-15,64-79`), and gcannon the other 48 (`16-63,80-127`), so the load generator is never what limits a pot. See [Hardware](/docs/hardware/).

- Each entry first passes a quick validation. One that fails isn't benchmarked.
- A warm-up, then three measured runs of 10 seconds: the best one counts.
- Requests per second counts every right answer, whatever its status: a 418 from the teapot or a 406 for sugar counts like a 200.
- A quarter of the requests answer 4xx. A run whose answers aren't split that way, within 3 points, doesn't count.
- Entries are ranked by requests per second. The p99 latency is shown beside it, but doesn't rank.

The results are on [the hackathon page](/hackathon/) on {{results}}.

## FAQ

### I've never sent a pull request. Is this for me?

Yes. [Build an entry](#build-an-entry), [Test locally](#test-locally) and [Submit](#submit) go from a fork of HttpArena to an open pull request, and every check that runs on the pull request is one you can run on your own machine first. Stuck? Ask on [Discord](https://discord.gg/H84B5ZqDXR).

### Can I use a framework?

Yes: your own parser, a library or a framework, anything in the poll's language. The rules every HttpArena entry follows still apply: each response is computed for its request, and nothing is cached.

### Do I have to show my code?

Not until the end. A pull request is public, and so is the code in it. To keep yours to yourself, send it compiled: a Dockerfile that starts `FROM` a public linux/amd64 image of yours, pinned by digest. Make the source public by {{results}} (a link in the pull request is enough), or the entry isn't ranked.

### How do I test on my own machine?

`./scripts/validate.sh <name>` runs the checks the pull request runs, and `HK_CONNS=256 ./scripts/benchmark.sh <name>` sends the bench host's requests over fewer connections. See [Test locally](#test-locally).

### What machine runs the final benchmark?

The bench host every HttpArena result comes from, an AMD Ryzen Threadripper PRO 3995WX with 64 cores: your pot gets 16 of them, with their 32 hardware threads, and gcannon the other 48. See [Hardware](/docs/hardware/).

### What counts, and what doesn't?

Every right answer counts, whatever its status: a 418 from the teapot or a 406 for sugar counts like a 200. An entry that answers a rule wrong fails validation, and isn't ranked. See the [rules for every entry](/docs/add-framework/implementation-rules/all-entries/) for what an entry may not do, such as caching answers.

### How is it ranked?

By requests per second in the final run, every entry back to back on the same machine. See [Ranking](#ranking).

### Can an AI agent build my entry?

Yes, by the same rules. [For AI agents](#for-ai-agents) is a checklist it can follow, and this guide is at [/hackathon/llms.txt](/hackathon/llms.txt) as markdown.

## For AI agents

A checklist to follow from an empty clone to an open pull request. This guide is also at [/hackathon/llms.txt](/hackathon/llms.txt) as markdown.

**Goal:** an HTTP/1.1 server in {{language}} that answers HTCPCP exactly as [The test](#the-test) says, as fast as it can, submitted as a pull request to `http-arena/HttpArena` before {{deadline_iso}}.

1. Fork `http-arena/HttpArena`, clone the fork, and work on a new branch.
2. Pick a name for the entry: lowercase letters, digits and hyphens, not yet taken under `frameworks/`. The steps below call it `my-teapot`.
3. Create `frameworks/my-teapot/meta.json` as in [Build an entry](#build-an-entry), with `"tests": ["htcpcp"]`, `"enabled": true` and the poll's language.
4. Create `frameworks/my-teapot/Dockerfile`, and the server's source beside it. The server listens on port 8080 (the container runs with host networking), speaks HTTP/1.1 and keeps connections alive.
5. Implement [The test](#the-test): every rule, the menu, the 23 coffee schemes byte for byte, `Safe`, and `text/plain` bodies.
6. Run `./scripts/validate.sh my-teapot`. Acceptance: it prints `PASS: my-teapot answers HTCPCP by the rules` and exits 0. Fix the server and run it again until it does.
7. Optionally, measure it: `HK_CONNS=256 ./scripts/benchmark.sh my-teapot` (Linux, with gcannon installed).
8. Commit only `frameworks/my-teapot/`, push the branch to the fork, and open a pull request to `http-arena/HttpArena` with *Allow edits from maintainers* ticked, titled `my-teapot: an HTCPCP pot for the December Hackathon`.

Constraints:

- Use one language: {{language}}.
- Compute every response for its request: no cached answers, no responses precomputed per request, and no special case for the benchmark's requests.
- Follow the [rules for every entry](/docs/add-framework/implementation-rules/all-entries/).
- Change nothing outside `frameworks/my-teapot/`.
- Push nothing after {{deadline}}.
