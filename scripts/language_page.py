"""The language pages, /frameworks/lang/<language>/: which framework of a language is
fast, and how the language does against others. gen_leaderboard_data.py puts the
document around it and passes the numbers in."""
from __future__ import annotations

import datetime
import html as _html
import re
from urllib.parse import quote

from seo import (
    FW_NAMES, SEO_LANG_ALIAS, SEO_KNOWN, SEO_LANG_PEERS, _seo_lang, _website, _fw_name,
    _lang_seo)
from site_common import (
    SITE, SCOPE_NAME, OVERALL_SCOPES, DEFAULT_SCOPE, LEAGUE_COL, LEAGUE_WHY, _league_plain, _league_many, _league_one,
    _cap, _league, _by_league, _fw_url, _lang_url, _compare_url, _and, _scroll, _faq_html,
    _faq_node, _updated_line)


def _long_date(day):
    """"December 15, 2026" for "2026-12-15"."""
    d = datetime.date.fromisoformat(day)
    return f"{d:%B} {d.day}, {d.year}"


def _lead_scope(scopes):
    """The family a language's summary is written about: the board's default one
    where the language has a row in it, the first it has otherwise."""
    if scopes.get(DEFAULT_SCOPE):
        return DEFAULT_SCOPE
    return next((s for s, rows in scopes.items() if rows), None)


# What a family measures, in words that do not need the board.
SCOPE_PLAIN = {"h1": "everyday web requests: plain and JSON responses, compression, "
                     "encryption, short-lived connections and response times",
               "h2": "requests over HTTP/2", "h3": "requests over HTTP/3",
               "gw": "requests through a reverse proxy", "grpc": "gRPC calls",
               "ws": "WebSocket messages", "db": "requests that read from a database"}
SCOPE_COL = {**SCOPE_NAME, "gw": "Behind a proxy"}

# The languages every language is compared with, next to the ones it is searched against.
LANG_COMPARED = ("Rust", "Go", "Java", "C#", "C++", "JS", "TS", "Python", "PHP", "Ruby", "Kotlin")


def league_leaders(lang_scopes, lang_overall):
    """(family, league) -> the best composite of any language, what a score of 100 is.
    The overall composite is the family "all"."""
    best = {}
    for lang, scopes in lang_scopes.items():
        for scope, rows in [*scopes.items(), ("all", lang_overall.get(lang, ()))]:
            for r in rows:
                key = (scope, _league(r[1]))
                best[key] = max(best.get(key, 0), r[3])
    return best


def _speed(row, scope, leaders):
    """A row's composite as a share of its league's leader, 0 to 100. Rounded down,
    so that only the leader is a 100, but never to a 0 for something that was measured."""
    top = leaders.get((scope, _league(row[1])))
    return max(int(100 * row[3] / top), 1 if row[3] else 0) if top else 0


def _bar(n):
    return '<span class="spd"><i style="width:%d%%"></i></span><b>%d</b>' % (n, n)


def _name_cell(fw, tuned=False, about=True, meta=None):
    """An entry in a table: its name and, with `about`, what it is and where to find it."""
    e = _html.escape
    name, text = FW_NAMES.get(fw, (fw, ""))[:2]
    # the entry's own name where the two differ by more than case and punctuation:
    # it is what the board, the badges and the entry's page call it
    plain = lambda s: re.sub(r"[^a-z0-9]", "", s.lower())
    other = ' <span class="fw-kind">%s</span>' % e(fw) if plain(fw) != plain(name) else ""
    mark = (' <span class="fw-kind">tuned</span>'
            if tuned and "tuned" not in name + fw else "")
    m = (meta or {}).get(fw, {})
    repo = m.get("repo") or ""
    links = [(u, t) for u, t in ((_website(fw, m), "Website"),
                                 (repo, "GitHub" if "//github.com/" in repo else "Source")) if u]
    return ('<a href="%s">%s</a>%s%s' % (_fw_url(fw), e(name), other, mark)
            + ('<span class="abt">%s</span>' % e(text) if about and text else "")
            + ('<span class="out">%s</span>' % " ".join(
                '<a href="%s" rel="noopener">%s</a>' % (e(u), t) for u, t in links)
               if about and links else ""))


def _lang_table(rows, scopes, leaders, col, caption, meta):
    """One league of a language by its overall composite, best first, with a column per
    protocol: the board's rack, as a table."""
    e = _html.escape
    cells = {s: {r[0]: r for r in scopes.get(s, ())} for s in OVERALL_SCOPES}
    cols = [s for s in OVERALL_SCOPES if any(r[0] in cells[s] for r in rows)]

    def bay(r, s):
        c = cells[s].get(r[0])
        if not c:
            return '<td class="by"><span class="nil">&ndash;</span></td>'
        n = _speed(c, s, leaders)
        return ('<td class="by"><a href="%s" title="%s composite %d, rank %d of %d">%d'
                '<i style="width:%d%%"></i></a></td>'
                % (e(c[6]), SCOPE_NAME[s], c[3], c[4], c[5], n, n))
    body = "".join(
        '<tr%s><td class="no"><span%s>%d</span></td><td class="en">%s</td>'
        '<td class="ov"><span class="led7" title="Overall composite %d"><b>%d</b><i style="width:%d%%"></i>'
        '</span></td>%s<td class="wr"><a href="%s">%d<small> of %d</small></a></td></tr>'
        % (' class="tuned"' if r[2] else "", ' class="r%d"' % pos if pos < 4 and len(rows) > 3 else "", pos,
           _name_cell(r[0], r[2], meta=meta), r[3], _speed(r, "all", leaders), _speed(r, "all", leaders),
           "".join(bay(r, s) for s in cols), e(r[6]), r[4], r[5])
        for pos, r in enumerate(rows, 1))
    return _scroll('<table class="rackt"><caption>%s</caption><thead><tr><th class="no">#</th><th>%s</th>'
                   '<th class="ov">Overall</th>%s<th class="wr">World rank</th></tr></thead>'
                   "<tbody>%s</tbody></table>"
                   % (e(caption), e(col), "".join('<th class="by">%s</th>' % SCOPE_NAME[s] for s in cols), body))


def _lang_standing(lang, scope, league, lang_scopes, leaders):
    """(popular row, fastest row) of a language in one league, either None. The
    fastest is taken from the entries in their default configuration where there is
    one: a tuned entry of one language against a default one of another says more
    about the tuning than about the language."""
    rows = [r for r in (lang_scopes.get(lang) or {}).get(scope, ()) if _league(r[1]) == league]
    known = next((r for fw in SEO_KNOWN.get(lang, ()) for r in rows if r[0] == fw), None)
    fastest = next((r for r in rows if not r[2]), rows[0] if rows else None)
    return (known if league == "framework" else None), fastest


def _lang_versus(lang, scope, league, lang_scopes, leaders):
    """The table of languages, fastest first, with this one marked."""
    wanted = dict.fromkeys((lang, *SEO_LANG_PEERS.get(lang, ()), *LANG_COMPARED))
    rows = []
    for other in wanted:
        known, fastest = _lang_standing(other, scope, league, lang_scopes, leaders)
        if fastest:
            rows.append((_speed(fastest, scope, leaders), other, known, fastest))
    if len(rows) < 2 or lang not in [r[1] for r in rows]:
        return ""
    rows.sort(key=lambda r: -r[0])
    popular = any(r[2] for r in rows)

    def cell(r):
        return ('<td class="sp">%s<span class="abt">%s</span></td>'
                % (_bar(_speed(r, scope, leaders)), _name_cell(r[0], r[2], about=False).split(
                    ' <span class="fw-kind">')[0]) if r else '<td class="sp">&mdash;</td>')
    body = "".join(
        "<tr%s><td>%s</td>%s%s</tr>"
        % (' class="me"' if other == lang else "",
           "<b>%s</b>" % _html.escape(_seo_lang(other)) if other == lang
           else '<a href="%s">%s</a>' % (_lang_url(other), _html.escape(_seo_lang(other))),
           cell(fastest), cell(known) if popular else "")
        for _s, other, known, fastest in rows)
    return _scroll('<table class="spt vs"><thead><tr><th>Language</th><th>Fastest %s</th>%s</tr></thead>'
                   "<tbody>%s</tbody></table>"
                   % ("framework" if league in ("framework", "experimental") else "server",
                      "<th>Popular framework</th>" if popular else "", body))


def _lang_protocols(scopes, leaders):
    """The families the overall composite leaves out, one table per league: an entry a
    row, a family a column."""
    others = [s for s in scopes if s not in OVERALL_SCOPES and scopes[s]]
    out = []
    for league in dict.fromkeys(lg for s in others for lg, _r in _by_league(scopes[s])):
        cells = {}
        for s in others:
            for r in scopes[s]:
                if _league(r[1]) == league:
                    cells.setdefault(r[0], {})[s] = r
        cols = [s for s in others if any(s in c for c in cells.values())]
        order = sorted(cells, key=lambda fw: (-len(cells[fw]), -max(
            _speed(r, s, leaders) for s, r in cells[fw].items()), fw.lower()))
        body = "".join(
            "<tr><td>%s</td>%s</tr>" % (_name_cell(fw, any(r[2] for r in cells[fw].values()), about=False),
                "".join('<td class="n">%s</td>' % (
                    '<a href="%s">%d</a>' % (_html.escape(cells[fw][s][6]),
                                             _speed(cells[fw][s], s, leaders))
                    if s in cells[fw] else "&ndash;") for s in cols))
            for fw in order)
        out.append((league, _scroll(
            '<table class="spt pr"><thead><tr><th>%s</th>%s</tr></thead><tbody>%s</tbody></table>'
            % (LEAGUE_COL.get(league, "Entry"),
               "".join('<th class="n">%s</th>' % _html.escape(SCOPE_COL[s]) for s in cols), body))))
    return others, out


def _lang_faq(lang, scopes, overall, entries, lang_scopes, leaders):
    """[(question, answer)] for one language, from the rows its tables are built from.

    The questions are the ones people type ("best rust web framework", "is haskell
    fast", "c# vs rust performance"). Readers and assistants both quote a sentence
    and not a table cell, so the answers are sentences, emitted again as FAQPage data.
    A speed score is only ever set against one of the same league (#1461).
    """
    e, name = _html.escape, _seo_lang(lang)
    scope = _lead_scope(scopes)
    if not scope:
        return []
    qa = []
    league, rows = _by_league(scopes[scope])[0]
    one = "web framework" if league in ("framework", "experimental") else "web server"
    what = "everyday web requests" if scope == DEFAULT_SCOPE else SCOPE_PLAIN[scope]
    best = dict(_by_league(overall)).get(league, [None])[0]
    top, score = rows[0], lambda r: _speed(r, scope, leaders)
    known, fastest = _lang_standing(lang, scope, league, lang_scopes, leaders)
    pop = [_fw_name(fw) for fw in SEO_KNOWN.get(lang, ()) if any(fw == x for x, _k in entries)]

    if len(rows) > 1:
        a = (f"For {what}, {_fw_name(top[0])} is the fastest {name} {one} we tested, with a speed score of "
             f"{score(top)} out of 100, followed by " + _and(f"{_fw_name(r[0])} ({score(r)})" for r in rows[1:3])
             + ". A score of 100 is the fastest result of any language.")
        if top[2] and fastest and not fastest[2]:
            a += (f" {_fw_name(top[0])} runs with settings tuned for speed; the fastest in its default "
                  f"configuration is {_fw_name(fastest[0])} ({score(fastest)}).")
        if best and best[0] != top[0]:
            a += f" Across all protocols we test, {_fw_name(best[0])} has the best overall score."
        qa.append((f"What is the fastest {name} {one}?", a))
    if len(pop) > 1 and league == "framework":
        qa.append((
            f"What is the best {name} web framework?",
            f"That depends on what you need. {_and(pop)} are well-known choices with an established "
            f"community, and {_fw_name(top[0])} is the fastest in our tests. For most "
            f"applications, documentation, ecosystem and the experience of your team matter more than "
            f"raw speed. The ranking on this page tells you how much performance a choice costs."))

    def standing(label, k, f):
        """"Rust reaches 97 with ntex and 54 with the popular Actix Web"."""
        s = f"{label} reaches {score(f)} with {_fw_name(f[0])}"
        return s + (f" and {score(k)} with the popular {_fw_name(k[0])}" if k and k[0] != f[0] else "")
    mine = standing(name, known, fastest)
    # "fastapi vs flask performance": the two best known against each other
    pair = [r for fw in SEO_KNOWN.get(lang, ()) for r in rows if r[0] == fw][:2]
    if len(pair) == 2:
        (a, b), (x, y) = map(_fw_name, (pair[0][0], pair[1][0])), map(score, pair)
        qa.append((
            f"{a} vs {b}: which is faster?",
            (f"{a} and {b} are about equally fast" if abs(x - y) <= 3 else f"{a if x > y else b} is faster")
            + f" for {what}: {a} has a speed score of {x} and {b} one of {y}."))
    # the newer protocols, where somebody was beaten
    lead = [(SCOPE_NAME[s], best_of) for s in ("h2", "h3", "grpc", "ws")
            for best_of in [dict(_by_league(scopes.get(s, ()))).get(league, [])]
            if s != scope and len(best_of) > 1]
    if lead:
        wins = {}
        for p, r in lead:
            wins.setdefault(_fw_name(r[0][0]), []).append(p)
        qa.append((
            f"Which {name} {one} is the fastest for {_and([p for p, _r in lead])}?",
            "In our tests, " + _and([f"{w} for {_and(ps)}" for w, ps in wins.items()]) + "."))
    qa.append((
        f"Is {name} fast for web applications?",
        f"On a scale where 100 is the fastest {one} of any language for {what}, {mine}. "
        f"The language sets the limits, but the choice of the framework often makes the "
        f"bigger difference."
        if len(rows) > 2 and score(rows[0]) > 2 * score(rows[-1]) else
        f"On a scale where 100 is the fastest {one} of any language for {what}, {mine}."))
    for peer in SEO_LANG_PEERS.get(lang, ("Rust", "Go")):
        k, f = _lang_standing(peer, scope, league, lang_scopes, leaders)
        if not f:
            continue
        other, d = _seo_lang(peer), score(fastest) - score(f)
        verdict = (f"{name} and {other} are about equally fast" if abs(d) <= 3 else
                   f"{name if d > 0 else other} is faster")
        qa.append((f"{name} vs {other}: which is faster on the web?",
                   f"{verdict} when comparing the fastest {one}s we tested: {mine}, while "
                   f"{standing(other, k, f)}."))
    if "engine" in {_league(k) for _fw, k in entries} and league == "framework":
        qa.append((
            "What is the difference between a web framework and an HTTP server?",
            "A framework gives you routing, middleware and easy access to requests and responses. "
            "A plain HTTP server or engine only handles the connection and leaves the rest to you. "
            "That makes it a different kind of tool, so we rank the two separately."))
    return [(e(q), e(a)) for q, a in qa]


def lang_content(lang, lang_scopes, overall, leaders, meta, all_entries, siblings=(), updated="",
               has_compare=False):
    """(title, description, HTML, JSON-LD nodes) of /frameworks/lang/<language>/ - which framework of a language is fast, and how
    the language does against others.

    Every number is a composite out of the badge index, the source the entry pages
    read, shown as a share of its league's leader (_speed). The order is that of the
    composite and the ranks are the published ones. One table per league and never
    one across them: a composite does not compare with one of another league (#1461).
    """
    e = _html.escape
    scopes = lang_scopes[lang]
    url, name, n = SITE + _lang_url(lang), _seo_lang(lang), len(all_entries)
    title, desc = _lang_seo(lang, scopes, all_entries, siblings, updated)
    faq = _lang_faq(lang, scopes, overall, all_entries, lang_scopes, leaders)
    lead_scope = _lead_scope(scopes)
    leagues = _by_league(overall)
    link = lambda fw: '<a href="%s"><b>%s</b></a>' % (_fw_url(fw), e(_fw_name(fw)))

    # The answer first, in a few sentences. Readers skim it, search engines and
    # assistants quote it.
    out, one = [], "web server"
    if leagues:
        league, rows = leagues[0]
        top, score = rows[0], lambda r, s="all": _speed(r, s, leaders)
        if league in ("framework", "experimental"):
            one = "web framework"
        known = next((r for fw in SEO_KNOWN.get(lang, ()) for r in rows if r[0] == fw), None)
        if len(rows) > 1:
            a = ("%s is the best performing %s %s in our benchmark, with an overall score of "
                 "<b>%d out of 100</b>." % (link(top[0]), e(name), one, score(top)))
            if top[2]:
                own = next((r for r in rows if not r[2]), None)
                a += " It runs with settings tuned for speed" + (
                    "; the best in its default configuration is %s with <b>%d</b>."
                    % (link(own[0]), score(own)) if own else ".")
            quick = next((r for r in dict(_by_league(scopes.get(DEFAULT_SCOPE, ()))).get(league, ())), None)
            if quick and quick[0] != top[0]:
                a += " For everyday web requests alone, %s is the fastest." % link(quick[0])
            if known and known[0] != top[0]:
                a += " The popular %s scores <b>%d</b>." % (link(known[0]), score(known))
        else:
            a = ("%s, a %s %s, reaches an overall score of <b>%d out of 100</b>."
                 % (link(top[0]), e(name), one, score(top)))
        a += " A score of 100 is the best %s of any language." % one
        out.append('<p class="lead-answer">' + a + "</p>")
    # counted from the tables below, so the sentence and the tables agree
    full = SEO_LANG_ALIAS.get(lang, name)
    counts = ["%s %s" % (len(rows) if len(rows) > 1 else "one", (_league_many if len(rows) > 1 else _league_one)(
        lg, full if i == 0 else "")) for i, (lg, rows) in enumerate(leagues)]
    if counts:
        out.append("<p>We tested %s on the same machine, with the same tests, so you can see how fast "
                   "%s for REST APIs, backends and web applications.%s</p>"
                   % (e(_and(counts)), "they are" if len(overall) > 1 else "it is",
                      ' Last measured on <time datetime="%s">%s</time>.' % (updated, _long_date(updated))
                      if updated else ""))
    acts = ['<a class="btn" href="%s">Compare two %s frameworks</a>' % (_compare_url(lang), e(name))
            ] if has_compare else []
    acts.append('<a class="btn" href="%s">Compare with other languages</a>' % _compare_url(None))
    out.append('<p class="acts">' + "".join(acts) + "</p>")

    def table(league, rows):
        return _lang_table(rows, scopes, leaders, LEAGUE_COL.get(league, "Entry"),
                           _cap(_league_plain(league, name)) + ", overall score", meta)

    for league, rows in leagues[:1]:
        out.append('<h2 id="ranking">%s</h2>' % e(
            _cap(_league_plain(league, name)) + " ranked by performance" if len(rows) > 1
            else f"{name} {one} performance"))
        out.append("<p>The overall score adds up the results for all protocols, so it rewards speed "
                   "as well as breadth: no points for a protocol an entry does not take part in. "
                   "If you only need plain HTTP, look at the HTTP/1.1 column.</p>")
        if any(r[2] for r in rows):
            out.append('<p class="note">Striped entries are tuned: they run with settings chosen for speed, '
                       "and their world rank is among all entries. The others use the defaults you get out "
                       "of the box and are ranked without the tuned ones.</p>")
        out.append(table(league, rows))
        versus = _lang_versus(lang, lead_scope, league, lang_scopes, leaders)
        if versus:
            peers = [_seo_lang(x) for x in SEO_LANG_PEERS.get(lang, ("Rust", "Go")) if x in siblings]
            out.append('<h2 id="languages">%s compared to %s</h2>'
                       % (e(name), e(", ".join(peers) + " and other languages" if peers
                                     else "other languages")))
            out.append("<p>How fast is %s next to other languages? This compares %s (%s): "
                       "the fastest %s of each language%s.</p>"
                       % (e(name), SCOPE_PLAIN[lead_scope], SCOPE_NAME[lead_scope], one,
                          ", and a popular one" if league == "framework" else ""))
            out.append(versus)

    pairs = [fw for fw in SEO_KNOWN.get(lang, ()) if any(fw == x for x, _k in all_entries)][:3]
    if has_compare and len(pairs) > 1:
        out.append('<h2 id="versus">Popular comparisons</h2><ul>' + "".join(
            '<li><a href="%s#%s-vs-%s">%s vs %s</a></li>'
            % (_compare_url(lang), quote(a), quote(b), e(_fw_name(a)), e(_fw_name(b)))
            for i, a in enumerate(pairs) for b in pairs[i + 1:]) + "</ul>")

    for league, rows in leagues[1:]:
        out.append('<h2 id="%s">%s</h2>' % (league, e(_cap(_league_plain(league, name)))))
        out.append("<p>%s</p>" % LEAGUE_WHY.get(league, "Ranked separately."))
        out.append(table(league, rows))

    others, tables = _lang_protocols(scopes, leaders)
    if tables:
        out.append('<h2 id="protocols">%s performance with %s</h2>'
                   % (e(name), e(_and({"gw": "a reverse proxy", "db": "a database"}.get(s, SCOPE_NAME[s])
                                      for s in others))))
        out.append("<p>Not part of the overall score, because these tests measure more than the entry "
                   "itself. Again, 100 is the fastest of any language.</p>")
        for league, markup in tables:
            out.append(("<h3>%s</h3>" % e(_cap(_league_plain(league, name))) if len(tables) > 1 else "") + markup)

    listed = {r[0] for rows in scopes.values() for r in rows}
    rest = sorted((fw for fw, _k in all_entries if fw not in listed), key=str.lower)
    if rest:
        out.append("<p>Also tested, but without a ranking yet: %s.</p>"
                   % ", ".join(_name_cell(fw, about=False) for fw in rest))
    if faq:
        out.append('<h2 id="faq">Frequently asked questions</h2>' + _faq_html(faq))
    out.append('<h2 id="method">How we test</h2>'
               "<ul><li>Every entry runs in a container on the same machine, with the same tests.</li>"
               "<li>The implementations are open source, and maintainers and the community can improve them.</li>"
               '<li>A score is an entry\'s <a href="/docs/scoring/composite-score/#overall-composite">composite score</a>, '
               "as a share of the best one in its category. Frameworks that leave work such as routing "
               'to you <a href="/docs/scoring/completeness/">lose some points</a>.</li>'
               '<li>More: <a href="/docs/test-profiles/">what each test measures</a>, '
               '<a href="/docs/hardware/">the machine</a> and '
               '<a href="/docs/add-framework/">how to add a framework</a>.</li></ul>')
    if len(siblings) > 1:
        out.append('<h2>Web frameworks in other languages</h2><p class="langs">' + " ".join(
            '<a href="%s">%s</a>' % (_lang_url(x), e(_seo_lang(x))) for x in siblings if x != lang) + "</p>")
    out.append(_updated_line(updated, '<a href="/frameworks/">All frameworks</a> · '
                                      '<a href="/">Open the leaderboard</a>'))

    graph = [
        {"@type": "CollectionPage", "@id": url + "#page", "name": title, "description": desc,
         "url": url, "inLanguage": "en", "isPartOf": {"@id": SITE + "/#website"},
         "publisher": {"@id": SITE + "/#org"},
         **({"dateModified": updated} if updated else {})},
        {"@type": "BreadcrumbList", "@id": url + "#crumbs", "itemListElement": [
            {"@type": "ListItem", "position": 1, "name": "Frameworks",
             "item": SITE + "/frameworks/"},
            {"@type": "ListItem", "position": 2, "name": name, "item": url}]},
    ] + ([{"@type": "ItemList", "@id": url + "#ranking-" + league,
           "name": _cap(_league_plain(league, name)) + " ranked by performance",
           "itemListOrder": "https://schema.org/ItemListOrderDescending",
           "numberOfItems": len(rows),
           "itemListElement": [{"@type": "ListItem", "position": i + 1, "name": _fw_name(r[0]),
                                "url": SITE + _fw_url(r[0])}
                               for i, r in enumerate(rows)]}
          for league, rows in leagues]
         + ([_faq_node(url, faq)] if faq else []))
    return title, desc, "".join(out), graph
