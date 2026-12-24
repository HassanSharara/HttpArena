"""/hackathon/ and its guide: the page (its dates, the poll, the results, how it works, how to
start, the test with Try the pot, a few questions), /hackathon/guide/ (everything in detail) and
/hackathon/llms.txt (the guide as markdown, for agents)."""

import html as _html
import json
import random
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "scripts" / "hackathon"))

import gen_leaderboard_data as g  # noqa: E402
import htcpcp as h  # noqa: E402

JS = ROOT / "site" / "root" / g.HACKATHON_JS.lstrip("/")
NODE = shutil.which("node")


def hackathon():
    return json.loads(g.HACKATHON.read_text(encoding="utf-8"))


def page(rows=None, hk=None):
    """The page, with rows as the saved htcpcp results (none when None), and hackathon.json as
    it is unless hk is given."""
    hk = hk or hackathon()
    about = g._static_links(g._doc_html(g.HACKATHON_MD.read_text(encoding="utf-8"), "", "hackathon", g._doc_ids()))
    saved = g.RESULTS
    g.RESULTS = {"htcpcp-4096": rows or [], "baseline-4096": [{"framework": "actix", "rps": 9}]}
    try:
        return g._hackathon_page(hk, about)
    finally:
        g.RESULTS = saved


def guide(hk=None):
    """The guide page, as build_hackathon_page() writes it."""
    md = g.HACKATHON_GUIDE_MD.read_text(encoding="utf-8")
    return g._hackathon_guide_page(hk or hackathon(), g._static_links(g._doc_html(md, "", "hackathon-guide", g._doc_ids())))


def llms(hk=None):
    return g._hackathon_llms(hk or hackathon(), g.HACKATHON_GUIDE_MD.read_text(encoding="utf-8"))


class HackathonPageTests(unittest.TestCase):
    def test_the_page_links_the_poll_and_says_how_it_works(self):
        html = page()
        self.assertIn('href="%s"' % hackathon()["poll"], html)
        self.assertIn('<link rel="canonical" href="https://http-arena.com/hackathon/">', html)
        self.assertIn(">How it works</h2>", html)
        self.assertIn(">The test: HTCPCP</h2>", html)

    def test_an_empty_table_says_so(self):
        html = page([])
        self.assertIn('class="hk-empty"', html)

    def test_the_saved_results_are_ranked_by_requests_per_second(self):
        html = page([
            {"framework": "slow-pot", "rps": 1000, "p99_latency": "9.1ms"},
            {"framework": "fast-pot", "rps": 2500000, "p99_latency": "0.8ms"},
        ])
        rows = re.findall(r"<tr><td class=\"n\">(\d+)</td><td>(.*?)</td>", html)
        self.assertEqual([(n, re.sub(r"<[^>]+>", "", e)) for n, e in rows],
                         [("1", "fast-pot"), ("2", "slow-pot")])
        self.assertIn("2,500,000", html)
        self.assertNotIn('class="hk-empty"', html)
        # another profile's results are not the hackathon's
        self.assertNotIn(">actix<", html)

    def test_the_banner_tops_the_page_and_is_its_social_card(self):
        html = page()
        assets = ROOT / "site" / "root"
        for path in (g.HACKATHON_BANNER, g.HACKATHON_BANNER_CARD, "/assets/hackathon/banner-rail.webp"):
            self.assertTrue((assets / path.lstrip("/")).is_file(), path)
        body = html[html.index("<article"):]
        self.assertLess(body.index('class="hk-banner" src="%s"' % g.HACKATHON_BANNER), body.index("<h1"))
        self.assertIn('<meta property="og:image" content="https://http-arena.com%s">' % g.HACKATHON_BANNER_CARD, html)

    def test_the_site_ships_the_page(self):
        sh = (ROOT / "scripts" / "assemble_site.sh").read_text(encoding="utf-8")
        self.assertIn('cp -r generated/hackathon "$out/hackathon"', sh)
        board = (ROOT / "site" / "leaderboard" / "index.html").read_text(encoding="utf-8")
        self.assertIn("href:'/hackathon/'", board)
        # on top of the rail, open and collapsed: the card comes right before the composites
        for mode in ("true", "false"):
            self.assertIn("+ hackCard(%s)\n        + '<div class=\"rail-sec\"><div class=\"rail-h\">Composite</div>'" % mode, board)
        # on phones, where the rail and KVM rows are hidden: a visible link sits above the view select
        nav_mob = re.search(r'<div class="nav-mobile">(.*?)</div>', board, re.S).group(1)
        self.assertIn('<a class="mob-hack" href="/hackathon/"', nav_mob)
        self.assertLess(nav_mob.index('class="mob-hack"'), nav_mob.index('id="navSelect"'))

    def test_the_dates_are_written_out_from_hackathon_json(self):
        w = g._hk_words({"start": "2026-12-19T00:00:00Z", "deadline": "2026-12-31T18:00:00Z", "results": "2027-01-01"})
        self.assertEqual(w, {"start": "December 19", "start_at": "December 19 at 00:00 UTC", "start_iso": "2026-12-19T00:00:00Z",
                             "dates": "December 19 to 31", "deadline": "December 31 at 18:00 UTC",
                             "deadline_day": "December 31", "deadline_time": "18:00 UTC", "deadline_iso": "2026-12-31T18:00:00Z",
                             "results": "January 1", "language": "the language the poll picks",
                             "language_meta": "<the poll's language>"})
        w = g._hk_words({"start": "2027-01-28T09:00:00Z", "deadline": "2027-02-03T17:30:00Z", "results": "2027-02-04",
                         "language": "Zig"})
        self.assertEqual((w["dates"], w["deadline_time"], w["language"], w["language_meta"]),
                         ("January 28 to February 3", "17:30 UTC", "Zig", "Zig"))

    def test_the_pages_name_no_date_of_their_own(self):
        # every {{name}} in hackathon.md and hackathon-guide.md is one hackathon.json fills in, and
        # the clock counts to its times
        hk = hackathon()
        for src in (g.HACKATHON_MD, g.HACKATHON_GUIDE_MD):
            names = set(re.findall(r"\{\{(\w+)\}\}", src.read_text(encoding="utf-8")))
            self.assertTrue(names, src.name)
            self.assertLessEqual(names, set(g._hk_words(hk)), src.name)
        for text in (page(), guide(), llms()):
            self.assertNotIn("{{", text)
        self.assertIn('data-start="%s" data-deadline="%s" data-results="0"' % (hk["start"], hk["deadline"]), page())
        self.assertIn('data-results="1"', page([{"framework": "pot", "rps": 1, "p99_latency": "1ms"}]))

    def test_the_dates_read_without_the_script(self):
        # what needs hackathon.js shows only once <head> has set .hk-js; the dates are text anyway
        html = page()
        head = html[:html.index("</head>")]
        self.assertIn('classList.add("hk-js")', head)
        self.assertIn('<script src="%s" defer></script>' % g.HACKATHON_JS, html)
        w = g._hk_words(hackathon())
        hero = html[html.index('class="hk-hero"'):html.index('class="hk-clock"')]
        for text in (w["dates"], w["deadline_day"], w["results"]):
            self.assertIn(text, hero)
        schedule = re.search(r'<ol class="hk-phases".*?</ol>', html, re.S).group(0)
        self.assertEqual(re.findall(r'data-ph="(\w+)"', schedule), ["vote", "build", "prs", "final", "results"])

    def test_the_script_is_shipped(self):
        self.assertTrue(JS.is_file())
        # assemble_site.sh copies site/root as it is, so the script is served at /assets/hackathon/
        sh = (ROOT / "scripts" / "assemble_site.sh").read_text(encoding="utf-8")
        self.assertIn('cp -r root/. "$out/"', sh)

    def test_the_language_replaces_the_vote_once_it_is_set(self):
        hk = hackathon()
        hk["language"] = ""
        self.assertIn("data-vote", page(hk=hk))
        self.assertIn('"language": "<the poll\'s language>"', llms(hk))
        hk["language"] = "Zig"
        html = page(hk=hk)
        self.assertNotIn("data-vote", html)
        self.assertIn('<p class="hk-lang"><span>Language</span><b>Zig</b>', html)
        self.assertIn('href="%s"' % hk["poll"], html)
        # the guide's meta.json, and its rules for agents, name it
        self.assertIn('"language": "Zig"', llms(hk))
        self.assertIn("&quot;language&quot;: &quot;Zig&quot;", guide(hk))
        self.assertIn("Use one language: Zig.", llms(hk))

    def test_the_page_is_short(self):
        html = page([])
        # the results lead; how it works and how to start side by side; the test; the questions
        order = [html.index('id="%s"' % s) for s in ("results", "how-it-works", "start", "the-test-htcpcp", "faq")]
        self.assertEqual(order, sorted(order))
        duo = re.search(r'<div class="hk-duo">.*?id="the-test-htcpcp"', html, re.S).group(0)
        self.assertIn('id="how-it-works"', duo)
        self.assertIn('id="start"', duo)
        self.assertIn('href="#start">Be the first', html)
        self.assertNotIn("hk-podium", html)
        # no bar of section links, and the details are on the guide
        for gone in ("hk-jump", "hk-rules", "hk-schemes", "hk-qs", "sha256"):
            self.assertFalse(gone in html, gone)
        how = re.search(r'id="how-it-works".*?</ol>', html, re.S).group(0)
        self.assertEqual(len(re.findall(r"<li>", how)), 4)
        self.assertEqual(len(re.findall(r'<div class="hk-code"', html)), 3)

    def test_try_the_pot_is_closed_until_opened(self):
        html = page()
        self.assertIn('<details class="hk-try" id="try"><summary>', html)
        self.assertNotRegex(html, r'<details class="hk-try"[^>]* open')

    def test_the_top_three_stand_on_a_podium_ahead_of_everything(self):
        rows = [{"framework": "pot-%d" % i, "rps": 1000 * i, "p99_latency": "1ms"} for i in range(1, 6)]
        html = page(rows)
        podium = re.search(r'<ol class="hk-podium".*?</ol>', html, re.S).group(0)
        self.assertEqual(re.findall(r'class="hk-p-n">(.*?)</span>', podium), ["pot-5", "pot-4", "pot-3"])
        self.assertLess(html.index('id="results"'), html.index('id="how-it-works"'))

    def test_a_few_questions_open_one_by_one(self):
        md = g.HACKATHON_MD.read_text(encoding="utf-8")
        questions = re.findall(r"^### (.+)$", md.split("## FAQ", 1)[1], re.M)
        self.assertTrue(3 <= len(questions) <= 5, questions)
        html = page()
        summaries = re.findall(r'<details class="hk-q" id="[^"]+"><summary>(.*?)</summary>', html)
        self.assertEqual([_html.unescape(s) for s in summaries], questions)
        for answer in re.findall(r'<div class="hk-a">(.*?)</div>', html, re.S):
            self.assertLessEqual(len(re.sub(r"<[^>]+>", "", answer)), 200, answer)

    def test_the_page_and_the_guide_link_each_other(self):
        html, gd = page(), guide()
        for href in ('/hackathon/guide/"', '/hackathon/guide/#rules"', '/hackathon/guide/#faq"'):
            self.assertIn('href="' + href, html)
        self.assertIn('href="/hackathon/"', gd)
        self.assertIn('href="/hackathon/llms.txt"', gd)
        # between the two pages, a link opens where it is
        for text in (html, gd):
            self.assertNotRegex(text, r'href="/hackathon/[^"]*" target="_blank"')
        # every #anchor the guide links to is one of its own headings
        ids = set(re.findall(r'id="([^"]+)"', gd))
        for anchor in re.findall(r'href="#([^"]+)"', gd):
            self.assertIn(anchor, ids)
        for anchor in re.findall(r'href="/hackathon/guide/#([^"]+)"', html):
            self.assertIn(anchor, ids)


class HackathonGuideTests(unittest.TestCase):
    def test_the_guide_has_its_own_head(self):
        gd = guide()
        self.assertIn('<link rel="canonical" href="https://http-arena.com/hackathon/guide/">', gd)
        self.assertIn('<meta property="og:url" content="https://http-arena.com/hackathon/guide/">', gd)
        self.assertIn('<meta property="og:image" content="https://http-arena.com%s">' % g.HACKATHON_BANNER_CARD, gd)
        self.assertIn("<title>Hackathon guide – HttpArena</title>", gd)
        desc = re.search(r'<meta name="description" content="([^"]+)">', gd).group(1)
        self.assertNotEqual(desc, re.search(r'<meta name="description" content="([^"]+)">', page()).group(1))
        # a sheet of the runbook, not the hero
        self.assertIn("doc-wrap sheet-page hk-guide", gd)
        self.assertNotIn("hk-hero", gd)

    def test_the_guide_holds_everything(self):
        gd = guide()
        sections = re.findall(r'<h2 id="([^"]+)">', gd)
        self.assertEqual(sections, ["schedule", "rules", "the-test", "build-an-entry", "test-locally", "submit",
                                    "ranking", "faq", "for-ai-agents"])
        # the contents list them all
        toc = re.search(r'<nav class="hk-toc".*?</nav>', gd, re.S).group(0)
        self.assertEqual(re.findall(r'href="#([^"]+)"', toc), sections)
        w = g._hk_words(hackathon())
        text = _html.unescape(re.sub(r"<[^>]+>", " ", gd))
        for fact in (w["start_at"], w["deadline"], w["results"], "pinned by digest", "linux/amd64",
                     "isn't ranked", "Allow edits from maintainers", "/benchmark -f my-teapot", "HK_CONNS=256",
                     "SKIP_TUNE=true", "PASS: my-teapot answers HTCPCP by the rules", "short and stout", "if-user-awake",
                     "4,096 keep-alive connections", "Threadripper"):
            self.assertIn(fact, text, fact)
        self.assertIn('href="/docs/add-framework/implementation-rules/all-entries/"', gd)
        self.assertNotIn('href="#doc=', gd)

    def test_the_guide_shows_the_rules_as_cards_and_the_schemes_as_chips(self):
        gd = guide()
        rules = re.search(r'<ul class="hk-rules">(.*?)</ul>', gd, re.S).group(1)
        self.assertEqual(re.findall(r"<li><strong>(.*?)</strong>", rules),
                         ["Method", "Content type", "Body", "Target", "The teapot", "Additions", "The coffee", "Safe"])
        self.assertIn("<strong>The coffee</strong> Anything else", rules)
        chips = re.search(r'<ul class="hk-schemes">(.*?)</ul>', gd, re.S).group(1)
        self.assertEqual(re.findall(r"<code>(.*?)</code>", chips), h.SCHEMES)
        # the menu is the body of every 406, as htcpcp.py writes it
        self.assertIn('<code class="language-text">%s</code>' % ", ".join(h.MENU), gd)

    def test_the_coffee_schemes_are_the_rfcs_twenty_three(self):
        md = g.HACKATHON_GUIDE_MD.read_text(encoding="utf-8")
        # the guide's text blocks are the menu (one line) and the schemes (a line each)
        blocks = [b.split("\n") for b in re.findall(r"```text\n(.*?)\n```", md, re.S)]
        block = next(b for b in blocks if len(b) > 1)
        self.assertEqual(block, h.SCHEMES)
        self.assertEqual(len(set(block)), 23)
        self.assertIn("%4Baffee", block)
        self.assertIn("caf%C3%E8", block)

    def test_the_guides_meta_json_takes_part(self):
        block = re.search(r"```json\n(.*?)```", llms(), re.S).group(1)
        meta = json.loads(block)
        # what scripts/hackathon/lib.sh's hk_entry and the final run (enabled entries) need
        self.assertEqual(meta["tests"], ["htcpcp"])
        self.assertIs(meta["enabled"], True)
        self.assertEqual(meta["display_name"], "my-teapot")

    def test_the_agents_checklist_goes_from_a_clone_to_a_pull_request(self):
        md = llms()
        agents = md.split("## For AI agents", 1)[1]
        steps = re.findall(r"^\d+\. (.+)$", agents, re.M)
        self.assertGreaterEqual(len(steps), 6)
        self.assertIn("Fork", steps[0])
        self.assertIn("pull request", steps[-1])
        for must in ("**Goal:**", "./scripts/validate.sh my-teapot", "Acceptance:", "exits 0", "Constraints:",
                     "frameworks/my-teapot/meta.json", "frameworks/my-teapot/Dockerfile", hackathon()["deadline"]):
            self.assertIn(must, agents, must)

    def test_llms_txt_is_the_guide_as_markdown(self):
        md = llms()
        self.assertTrue(md.startswith("# HttpArena December Hackathon: guide\n\n> "))
        # plain ASCII, so it reads the same whatever charset it is served with
        md.encode("ascii")
        # every link is absolute: an agent fetches this file on its own
        self.assertNotRegex(md, r"\]\((?!https?://)")
        self.assertIn("](https://http-arena.com/hackathon/guide/#the-test)", md)
        self.assertIn("](https://http-arena.com/docs/add-framework/implementation-rules/all-entries/)", md)
        # the guide's sections, as the markdown has them
        for heading in re.findall(r"^## .+$", g.HACKATHON_GUIDE_MD.read_text(encoding="utf-8"), re.M):
            self.assertIn("\n" + heading + "\n", md)

    def test_the_build_writes_the_page_the_guide_and_llms_txt(self):
        with tempfile.TemporaryDirectory() as d:
            saved = g.HACKATHON_OUT
            g.HACKATHON_OUT = Path(d) / "hackathon"
            try:
                g.build_hackathon_page()
            finally:
                g.HACKATHON_OUT = saved
            out = Path(d) / "hackathon"
            self.assertTrue((out / "index.html").is_file())
            self.assertIn("<h1 class=\"doc-title\">Hackathon guide</h1>", (out / "guide" / "index.html").read_text(encoding="utf-8"))
            self.assertEqual((out / "llms.txt").read_text(encoding="utf-8"), llms())

    def test_the_sitemap_lists_the_guide(self):
        src = (ROOT / "scripts" / "gen_leaderboard_data.py").read_text(encoding="utf-8")
        sitemap = src[src.index("def write_sitemap("):]
        sitemap = sitemap[:sitemap.index("\ndef ")]
        self.assertIn('urls.append((SITE + "/hackathon/"', sitemap)
        self.assertIn("urls.append((SITE + HACKATHON_GUIDE_URL", sitemap)


def fields(raw):
    """(method, target, content type, body, Accept-Additions or None) of a request htcpcp.py wrote."""
    head, _, body = raw.decode("utf-8").partition("\r\n\r\n")
    lines = head.split("\r\n")
    method, target, _ = lines[0].split(" ", 2)
    headers = dict(line.split(": ", 1) for line in lines[1:])
    return method, target, headers["Content-Type"], body, headers.get("Accept-Additions")


def run_js(calls):
    """[name, args...] calls of hackathon.js's exports under node: each one's result, "error"
    for one that throws (a constant is returned as it is)."""
    runner = ("const h = require(process.argv[1]);"
              "const calls = JSON.parse(require('fs').readFileSync(process.argv[2], 'utf8'));"
              "process.stdout.write(JSON.stringify(calls.map(([f, ...a]) => {"
              " try { return typeof h[f] === 'function' ? h[f](...a) : h[f]; } catch (e) { return 'error'; } })));")
    with tempfile.TemporaryDirectory() as d:
        path = Path(d) / "calls.json"
        path.write_text(json.dumps(calls), encoding="utf-8")
        out = subprocess.run([NODE, "-e", runner, str(JS), str(path)], capture_output=True, text=True, timeout=120)
    if out.returncode:
        raise AssertionError("node failed: " + out.stderr)
    return json.loads(out.stdout)


def py_answer(target, body, header):
    try:
        return list(h.answer(target, body, header))
    except ValueError:
        return "error"


# Requests the validator never sends, at the edges of the rules: Try the pot answers them as
# htcpcp.py does, refusals included.
EDGES = [
    ("/pot-0", "start", "Cream;q=abc"),                      # the teapot answers before the additions are read
    ("/pot-00", "start", None), ("/pot-007", "start", "Rum"),
    ("/pot-1", "start", ""), ("/pot-1", "start", " , ,"), ("/pot-1", "brew", "Cream"),
    ("/pot-1", "start", "Rum;q=0.5, Cream;q=0.5, Skim;q=0.9, Almond"),
    ("/pot-1", "start", "Cream;Q=0.3, Skim;q = 0.4"), ("/pot-1", "start", "Cream;foo=bar;q=0.2, Skim;level=3"),
    ("/pot-1", "start", "Cream;q=1e-1, Skim;q=+.5"), ("/pot-1", "start", "Cream;q=1_0, Skim;q=2"),
    ("/pot-1", "start", "Cream;q=-1, Skim"), ("/pot-1", "start", "Cream;q=inf, Skim;q=1e400"),
    ("/pot-1", "start", "Cream;q=-0, Rum;q=-0.0"), ("/pot-1", "start", "Cream;q=nan"),
    ("/pot-1", "stop", "Whisky"), ("/pot-1", "stop", "Ketchup"), ("/pot-1", "start", "Sugar;q=0"),
    ("/pot-1", "start", "cream"), ("/pot-1", "start", ";q=0.5"),
    ("/pot-1", "start", "Cream;q="), ("/pot-1", "start", "Cream;q"), ("/pot-1", "start", "Cream;q=0x1"),
    ("/pot-1", "start", "Cream;q=1__0"), ("/pot-1", "start", "Cream,\tSkim;q=0.2\x0b"),
    ("/pot-1", "start", "Cream\x1c, Skim"), ("/pot-1", "start", "Cream\ufeff, Skim"),
    ("coffee://elsewhere/pot-2", "start", None), ("tea://localhost:8080/pot-2", "start", None),
    ("koffie://localhost:8080", "start", None), ("koffie:/localhost/pot-1", "start", None),
    ("/pot-", "start", None), ("/pot-x", "start", None), ("/pots-1", "start", None), ("pot-1", "start", None),
    ("", "start", None), ("/pot-1/", "start", None), ("/pot-\u00b2", "start", None),
]


@unittest.skipUnless(NODE, "node is not installed: Try the pot's answers are not checked")
class TryThePotTests(unittest.TestCase):
    """site/root/assets/hackathon/hackathon.js against scripts/hackathon/htcpcp.py."""

    def test_it_knows_the_rfcs_menu_schemes_and_content_types(self):
        got = run_js([["MENU"], ["ALCOHOL"], ["SCHEMES"], ["CONTENT_TYPES"], ["HOST"]])
        self.assertEqual(got, [h.MENU, sorted(h.ALCOHOL, key=h.MENU.index), h.SCHEMES, h.CONTENT_TYPES, h.HOST])

    def test_it_answers_like_the_validator(self):
        # the validator's own checks, rule by rule and scheme by scheme, then requests drawn as it draws them
        cases = [(f[1], f[3], f[4]) for f in (fields(raw) for _, raw, _ in h.fixed_checks(False))]
        self.assertTrue(all(isinstance(a, str) for _, _, a in cases[:3]))
        rnd = random.Random(2026)
        for _ in range(600):
            raw, _ = h.concrete(rnd, rnd.choice(h.kinds(8)))
            _, target, _, body, header = fields(raw)
            cases.append((target, body, header))
        cases += EDGES
        want = [py_answer(*c) for c in cases]
        got = run_js([["answer"] + list(c) for c in cases])
        self.assertEqual([(c, w, x) for c, w, x in zip(cases, want, got) if w != x], [])
        # the cases reach every answer, and refusals
        self.assertEqual({w[0] for w in want if w != "error"}, {200, 406, 418})
        self.assertEqual({w[1] for w in want if w != "error"}, {None, "no", "if-user-awake"})
        self.assertIn("error", want)
        self.assertIn([200, "if-user-awake", "black"], want)
        self.assertIn([200, "no", "stopped"], want)

    def test_it_writes_requests_like_the_validator(self):
        rnd = random.Random(7)
        cases = [fields(h.concrete(rnd, rnd.choice(h.kinds(8)))[0]) for _ in range(300)]
        self.assertEqual(run_js([["request"] + list(c) for c in cases]), [h.request(*c).decode() for c in cases])

    def test_it_starts_as_the_page_was_written(self):
        # the page carries Try the pot's first answer already, so the script changes nothing on load
        html = page()
        method, target, ctype, body, adds = g._HK_TRY
        want = list(h.answer(target, body, adds))
        req, res, why = run_js([["request", method, target, ctype, body, adds], ["response", want], ["explain", want, adds]])
        self.assertIn('<code id="hkReq">%s</code>' % _html.escape(req.replace("\r\n", "\n")), html)
        self.assertIn('<code id="hkRes">%s</code>' % _html.escape(res.replace("\r\n", "\n")), html)
        self.assertIn('<b id="hkCode" class="hk-status s%d">%d %s</b>' % (want[0], want[0], g._HK_REASONS[want[0]]), html)
        self.assertIn('<p class="hk-why" id="hkWhy" aria-live="polite">%s</p>' % _html.escape(why), html)


if __name__ == "__main__":
    unittest.main()
