# Decisions

## The HttpArena repository is the source

The results, what the site is generated from and the lambda's code (`site/lambda/`) all live in
the HttpArena repository. A merge changes them there and nothing here: the lambda is brought up
to date by running the repository's "Publish to genhttp.dev" workflow
(`.github/workflows/publish-genhttp.yml`) by hand. Its `scripts/publish_genhttp.py` sends the
site and the results as of main, and saves the code as a version only when it changed: the
publish writes a hash of the code into the version's specification and compares. A change made in
the editor, or pushed to this lambda's own git repository, is replaced by the next change to
`site/lambda/`: make it in HttpArena instead.

## The site is data, not a version

The site is what `scripts/gen_leaderboard_data.py` generated and `scripts/assemble_site.sh
--no-logs` laid out: the same tree GitHub Pages served, without the logs. Nearly every page of it
is generated from the results, so it changes whenever they do, and a version for every such
change is what the owner did not want: a version is the program. So the site is sent like the results,
through `api/ingest/site/`, and kept in the workspace; a deploy leaves it alone, and a
rollback of the code does not roll it back. An older site is put back by publishing its commit.

Every file is kept once, under `site/{sha256 of its content}`, and `site_files` says which content
each path is. A publish asks which content is kept, sends what is not, and then sends every path
at once: the site moves from one commit to the next in a single step, and ~1,500 distinct files
of a ~1,770-file site are sent the first time and only what changed after that. Content named by
neither the new paths nor the ones before them is deleted then, so a page in the middle of being
sent while the site changes still finds its file.

`Site.cs` serves it the way GitHub Pages did: a folder answers with its `index.html`, a folder
asked for without its slash is sent on to it with a 301, and a path that is nothing answers 404
with the site's own `404.html` - never the `index.html` of a folder above it. Types come from the
names, and ETags from the files, so a browser that has a page is told it is unchanged. Every
answer carries `Access-Control-Allow-Origin: *`, as on Pages: the docs' "Browse" links open
`openapi.json` in Redoc, which reads it from an origin of its own.

The pages link absolutely (`/docs/...`, `/data.js`): they are generated for the root of a domain.
That works at the lambda's own address and on a domain of its own, and not in a feature's preview
below `/features/.../`. Try a change to the site with `dotnet run` (see `tests/README.md`), not as a
feature.

## Fresh pages, kept fonts, compressed once

The results change with every publish, and a visitor must never see older ones than are online -
so every answer of the site is `Cache-Control: no-cache`: the browser keeps it, but asks again each
time, and with the ETag it has gets 304 without the content when nothing changed. The ETag is the
first half of the SHA-256 of what is sent (the Brotli copy has its own), the same in every run of
the lambda. Only the fonts (`.woff2`, `.woff`, `.ttf`, `.otf`) are kept for a year without asking:
they do not change, and one that does is meant to get a name of its own. The pages name their
files without a hash (`/data.js`, `/assets/sr/sr.css`), so nothing else can be kept that way;
names with the hash in them, written by `assemble_site.sh`, would let the scripts and styles be
kept too.

The server compresses what it sends on the fly, at Brotli's fastest: data.js went out as 280 KB.
So `assemble_site.sh` lays a copy beside every text file of 1 KB or more, `{path}.br`, compressed
at the best quality by `scripts/precompress_site.mjs` (Node's zlib, nothing to install) - data.js
is about 130 KB so, the board 10 KB instead of 14 - wherever that makes it 10% smaller. The copies
are files of the site like any other: kept by their SHA-256, sent when they changed (the output is
the same for the same file, so a publish of the same site sends nothing), deleted when the site no
longer has them. A client that takes `br` gets the copy for the path it asked for, with its own
ETag and `Vary: Accept-Encoding`; every other answer is sent as it is and compressed by the server,
as before. It is what GenHTTP's `Assets` do with `AllowPrecompressed`, which cannot be used here
as it is: the site is no tree of files but paths naming content, and a folder answers with its
`index.html`, which `Assets` leave to others - the board at `/` among them. Compressing in the
lambda instead, in the background the first time a file is asked for, was tried and dropped: the
publish has the time, and the first visitor after it gets the copy already.

Before that, `scripts/minify_site.mjs` takes the comments and whitespace out of the site's own
scripts and styles (`board.js` and `assets/`, not `assets/vendor/`): board.js goes out as 34 KB
instead of 54, sr.css as 28 instead of 38. It uses esbuild, the one package the site's build
installs - pinned in `scripts/package-lock.json`, installed by the workflow in a step that has no
secrets. Without it a local build keeps the files as they are; in CI it fails.

The board waits for data.js, so what it shows only of an opened entry - its description - is in
`details.js`, loaded with the first sign of interest in an entry. The numbers stay in data.js:
the popups and the change from one view to another draw from them at once.

## Results are snapshots, kept with their history

`POST api/ingest/publish` takes the repository's `site/data/` at one commit of main - entries,
results, benchmark machine - and replaces what the previous publish left. Each result row is kept
as the JSON `benchmark.sh` wrote, compacted, with a SHA-256 of it: a row whose hash did not change
is left alone, a changed one gets a new `result_history` entry, and one the snapshot no longer has
is removed and gets a history entry with no row. The same commit published twice with the same
data adds nothing, so running the workflow again is harmless.

The snapshot is read by the platform's `Serializer.Json` into the records of `Store.cs`: each
entry's `meta.json`, each row and the benchmark machine become a `JsonData` of their own. The
platform caps one parse at 100,000 nodes and a body at 16 MB, so the node cap applies to each row,
not to the snapshot, which holds about 82,000 nodes and 1.6 MB in all; a single row of more nodes
is refused with a 400. GenHTTP's own reader of a route's body does not know `JsonData`, so
`api/ingest/publish` takes the body as a stream and hands it to the serializer. A row is kept as
`JsonData` writes it: compact, in the order its properties came in, numbers as they were written,
non-ASCII and HTML-sensitive characters in strings as `\uXXXX`. A name an object gives twice keeps
its last value only.

The read routes write these rows back out as they are, in the shapes of `site/data/` - the files
are what everything that reads results already understands. `JsonText` writes the JSON around them
as text, escaping names and strings as `JsonData` does. They are built per request; with
~2,600 rows that is cheap, and nothing reads them often yet.

## Logs stay in the repository

The container log of every run is kept where `benchmark.sh` writes it, in the repository under
`site/static/logs/`, as the owner wants, and this lambda keeps no copy. The board links a log at
`logs/{profile}/{conns}/{framework dir}.log`, as it did on GitHub Pages; here that answers 302 to
the same file on `raw.githubusercontent.com`, as it is on main. The redirect is temporary so that
browsers don't remember it, and the links work wherever the board is served from. The lambda
kept gzipped copies until `V3__Drop_logs.sql` dropped their table.

## Who may publish

Everything below `api/ingest/` needs the header `X-Api-Key` to be the secret `ARENA_INGEST_KEY`,
compared in constant time and read per request, so a new key works without a deploy. Without the
secret set nothing gets in. The repository's workflow holds the same value as its secret
`ARENA_INGEST_KEY`, and the lambda's editor key - which saves and deploys a version when
`site/lambda/` changed - as `GENHTTP_EDITOR_KEY`.

## No "Made with GenHTTP Lambda" line yet

The pages are HttpArena's, generated by its own templates; adding the line is a change to
`site/leaderboard/index.html` and the docs template there, left to the owner.

## Tier votes: anonymous, one per browser and entry

`/tiers/` lists every framework entry under its tier (`meta.json`'s `type`: flagship, emerging or
experimental) and asks where each belongs; `api/votes` (`TierVotes.cs`) takes and counts the
votes. Nobody signs in, and nothing about a voter is kept:

- **A voter** is a random token the browser makes and keeps in localStorage (`ha-voter`), sent
  with each vote. `tier_votes` (`V4__Create_tier_votes.sql`) keeps one row per entry and
  `SHA-256(entry name + "\n" + token)`, never the token: the browser has one vote per entry, which
  it can change or take back (`tier: null`), and its votes on two entries cannot be matched up,
  here or in a copy of the database. A vote for the tier the entry is in says that tier is right.
- **The limits** (`Limits.cs`) count per network in memory and nowhere else: 300 votes in 10
  minutes, and 10 on one entry in a day. A network is the request's address
  (`request.Client.Address`, which the platform hands over as the visitor's): an IPv4 address, or
  the first 64 bits of an IPv6 one. Never `X-Forwarded-For`, which the sender writes. At most
  50,000 windows are kept; past that a new network is refused until the sweep, every ten minutes,
  drops the windows whose time is up. A restart forgets them all.
- **What that does not stop**: one vote per browser can be dodged with another browser or a
  private window, and the limits only bound what one network adds. The votes are a signal for the
  maintainers, not a decision, and the page says so; a vote that had to count exactly once per
  person would need sign-in, which this deliberately does without.
- **Which entries**: a vote is taken for an entry of the newest publish whose type is one of the
  three (`frameworks.meta`, no type counting as emerging, as on the board); any other name, an
  engine's or a proxy's included, answers 404. Votes key on the entry's name, its key in
  `frameworks.json`: a renamed entry starts again with none. Publishes leave `tier_votes` alone,
  so a vote outlives a publish that drops its entry, and counts again if the entry comes back.
- **Counting** is a `GROUP BY` over `tier_votes` per request, cheap for the few thousand rows it
  is likely to hold; counters kept per entry would be the next step if it ever is not.
- **The page** is generated in the repository like the rest of the site
  (`_tiers_page` in `scripts/gen_leaderboard_data.py`, over the entries that have a page), so it
  reads without JavaScript. `site/root/assets/sr/tiers.js` loads the votes once when the page
  opens and after each vote - no polling - and keeps what this browser voted beside its token
  (`ha-tier-votes`) to show it again. It calls an entry one "most would move" only from 3 votes
  up, a majority of them for another tier.

## The review rules are the docs, read from the site

`mcp` serves the rules to agents reviewing a pull request, through GenHTTP's Mcp module
(`Review.cs`). It holds no rule of its own. `scripts/gen_leaderboard_data.py` writes `rules.json`
into the site from the Knowledge Base: each page that says `rules: <scope>` in its front matter,
cut at its `##` headings with each section one rule, named `<page>#<heading id>` after the anchor
it has on the site, and with the sentence the section opens with; every profile's type-rules box,
and its Implementation Guidelines and Validation page cut at their `##` and `###` headings;
`add-framework/reviewing/`, the procedure; the checks of `add-framework/review-checks/`; and the
fields `meta.json` may hold. A rule therefore
changes in the docs, in a pull request to the repository, and reaches agents with the next publish
of the site, like any page: no version of this lambda is saved for it. What an agent applies is
what an author reads.

`rules.json` is read once per publish that changes it. The parsed book is kept with the SHA-256 of
the file it was read from, and read again when a call finds the site holding other content at that
path; the file is about 450 KB. `entry_rules` reads an entry's `meta.json` leniently, turns whatever
is wrong with the file into a finding instead of an error (a name given twice, which `JsonData`
keeps once, is found by reading the names off the text: `Declared.NamesIn`), and picks the pages by
scope: `all` binds every entry, `framework` the three tiers, `standard` every framework (a tuned
entry's code is Standard's) and `tuned` a framework in tuned mode (a framework without a valid mode
is read as standard, as the board reads it), `engine` and `infrastructure` their own type. Every
tool only reads, so there is nothing to sign in for.

## The answers are a checklist; the full text is a call away

An agent pays for every word a tool answers, and an answer it has to wade through is one it reads
less well. Printing every page that binds an entry, and the whole of every profile it runs, cost a
review of the entry with the most profiles some 77k tokens before a line of its code was read, of
which the rule text that decided the review was under 1k. So:

- **`entry_rules` is the checklist.** A header names the entry, its type, tier and mode and the
  commit the rules are from, once. Then the problems in `meta.json` and what it says to look into; the
  checks that bind the entry; each page that binds it under its link, once, with a line per rule that
  no check tests: its id and the sentence it
  opens with. The docs keep to that convention - a rule section opens with its rule - and the
  generator's tests hold them to it (`test_every_binding_rule_opens_with_its_rule`). The id is
  whole, `all-entries#compute-every-response`, as `rule` takes it and a finding cites it: a bare
  anchor under the page's name is shorter, but agents pass it on as it stands, and it names no
  rule. The pages of reference are named by the ids of their sections. Then the entry's line of
  each profile's box, as the docs state it - a line two profiles share once, under both - and a verdict template, the finding kinds
  of the reviewing page.
- **What an agent has to weigh is under "About this entry", not among the problems.** A family entered
  without all its scored profiles is a violation in a new entry and accepted in one already on the
  board, which `meta.json` does not tell apart: one line names every such family, and the check on it comes only with `isNew`.
- **An entry of the December Hackathon gets no checklist.** Its test, `htcpcp`, is no profile, and
  its rules are the hackathon's own: `entry_rules` answers where they are and which of the rules
  here still bind it. `rules.json` names the test and the page (`hackathon`).
- **Checks, not summaries.** A rule's opening sentence says what holds, but not how to find out, and
  an agent given only that passed what it had not looked at. `add-framework/review-checks/` says for
  each rule what passes, what fails and where to look, one line per check, with whom it binds (type,
  mode, profiles, new entries only) and the rule it cites. `entry_rules` prints those that bind the
  entry, and a rule's opening sentence only where no check tests it. The findings maintainers left on
  past pull requests decided what is on the page. The generator ends with an error on a check that
  cites no rule or names no profile. A tuned entry gets the boxes' Tuned lines alone where a check
  names the profile, since the checks for framework entries test the Standard line.
- **The full text is on demand.** `rule(id)` answers one rule, or up to 8 with commas between them, a page, a box or one line of it, or a
  section of a profile's page by its link. `profile` is for a profile whose code the pull request
  changes or whose contract is in doubt: its box, its contract without the sections on how it is run
  and scored (`PROFILE_RUN_SECTIONS` in the generator), and its validation checks by name, each read
  with `rule`.
- **`search_rules` answers a line per hit**, at most 30: the rules and the box lines first - a box
  line under its type's name, so that "json tuned" finds it - then the sections of the profiles'
  contracts, then the pages of reference. Validation is not searched (it says how a rule is tested,
  and its words buried the rules), nor where links go, and a word matches its other forms
  (-ing, -ed, -s) and itself with or without its hyphens. Where nothing holds every word, it names
  up to 10 that hold the most of them, at least half, and which words each lacks: a query of four
  words that misses by one still leads to the rule. Where nothing does, it says that the rules may
  leave the case open, which a review reports rather than decides.
- **Said once.** The server's instructions say what to call when and to cite every finding by its
  rule's link; the tools' descriptions say when to call each, and no answer carries a footer.

`tests/mcp.mjs` holds the biggest answers to a budget: the checklist of an entry running nearly
every profile, standard and tuned, and `profile("json")`. The fields the checklist reads have
defaults, so the code, which a publish saves before it sends the site, still answers from the
`rules.json` before it, with titles for the rules' lines, until the site arrives.
