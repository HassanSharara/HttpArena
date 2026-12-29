# Tests

## What has to keep working

- The site: `/` is the board, a folder answers with its `index.html` (`docs/scoring/`), a folder
  without its slash is sent on to it (`docs` answers 301 to `docs/`), and a path that is nothing
  answers 404 with the site's `404.html`. Every page answers exactly what `assemble_site.sh` laid
  out at the commit `api/site` names, with `Access-Control-Allow-Origin: *`.
- Visitors always get the newest results: every answer but a font is `Cache-Control: no-cache`, and
  asked for again with its ETag it is 304. Fonts are `max-age=31536000`. A client that takes `br`
  gets the `{path}.br` copy `assemble_site.sh` laid beside the file (data.js about 130 KB), which
  decompresses to exactly the file; the others get the file, compressed by the server.
- Publishing the same site twice sends nothing the second time; content no longer named by the
  site or the one before it is deleted.
- `api/frameworks`, `api/results/{slug}` and `api/host` answer exactly what the repository's
  `site/data/frameworks.json`, `results/{slug}.json` and `current.json` held at the commit
  published last.
- `logs/{profile}/{conns}/{name}.log` answers 302 to `site/static/logs/{profile}/{conns}/{name}.log`
  on `raw.githubusercontent.com`, main; a name that is no log answers 404.
- `api/ingest/` answers 401 without a key and 403 with a wrong one.
- `api/votes` answers every entry's votes by name, `{}` while there are none. A `POST` of
  `{ voter, framework, tier }` answers `{ framework, tier, votes }`; another from the same voter
  on the same entry replaces it, and `tier: null` takes it back. A voter token under 16
  characters or a tier other than the three answers 400; a name that is no flagship, emerging or
  experimental entry of the newest publish (an engine's, say) answers 404; the 11th vote on one
  entry from one network in a day answers 429.
- `tiers/` lists every framework entry that has a page, under its tier, with a button per tier.
- Publishing the same commit twice changes nothing; a row the snapshot drops is removed, with a
  history entry that has no row.
- `mcp` answers the Model Context Protocol as `http-arena`, with five read-only tools whose
  descriptions say when to call them: `review_guide` answers `add-framework/reviewing/`;
  `entry_rules` takes a `meta.json`, and whether the entry is new, and answers the checklist - the
  problems in it, the checks of `add-framework/review-checks/` that bind the entry, each with the id
  of its rule, every rule that binds the entry and that no check tests as a line under its page's
  link, then its line of each subscribed profile's box, never another mode's, and a verdict
  template. Every rule id in it is one `rule` answers. A `meta.json` whose tests list `htcpcp` gets
  the address of the hackathon's rules instead; `profile` answers a profile's rules, contract and validation checks by name, without
  the sections on how it is run; `rule` answers one rule by id or link, or several with commas between them, a page by its key, a
  profile's box by its id, one line of it as `json#tuned`, and a section of a profile's page by its
  link; `search_rules` answers a line per rule, box line or profile section that holds every word
  of a query, the binding ones first, never validation - or, where none does, those that hold most
  of the words, each with the words it lacks. No answer has a footer, and the checklist of an entry
  running nearly every profile stays under 32 KB, tuned or not, `profile("json")` under
  10 KB. An unknown profile or rule, or a `meta.json` that is not JSON, answers an error that says
  what there is.

## Against any address: read only

    node tests/smoke.mjs https://http-arena.com/

It only reads, so it is safe against the live lambda, and so does

    node tests/mcp.mjs https://http-arena.com/

which calls every tool of `mcp`. `tests/votes.mjs` votes, so it is for a local run only (below).

## Everything, against a local run

The writes are checked against `dotnet run` on a machine with the repository, never against the
live lambda. The platform's files (`Program.cs`, the `.csproj`, `Platform/`) come from a clone of
the lambda:

    git clone <the lambda's git address> run && cp -r site/lambda/. run/
    cd run && ARENA_INGEST_KEY=test dotnet run          # http://localhost:8080/, no site yet

Then generate the site and publish to it as the workflow does, but for the code, twice - the
second run must send nothing and say each publish is unchanged:

    python3 scripts/gen_leaderboard_data.py
    ARENA_URL=http://localhost:8080 ARENA_INGEST_KEY=test python3 scripts/publish_genhttp.py --skip code

and compare what it answers with the files: every page against `scripts/assemble_site.sh
--no-logs`, every `api/results/{slug}` against `site/data/results/{slug}.json`. Then the votes,
which need the data published first:

    node tests/votes.mjs http://localhost:8080/
