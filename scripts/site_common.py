"""What the generated pages share: addresses, the leagues, and small pieces of HTML.

No page is written here and nothing in here reads a result, so every module of the
site generator can import it."""
from __future__ import annotations

import html as _html
import re


def _scroll(table):
    """A table in a box of its own that scrolls sideways when the table is wider
    than the screen. Styled by .tbl-x in _docs_css(), which says why."""
    return '<div class="tbl-x">' + table + "</div>"


SITE = "https://http-arena.com"


def _updated_line(date, extra=""):
    """The visible date. Same string as dateModified, so a reader and a crawler
    are told the same day."""
    if not date:
        return extra and "<p>" + extra + "</p>"
    return ('<p class="updated">Results updated <time datetime="%s">%s</time>%s</p>'
            % (date, date, " · " + extra if extra else ""))


def _slug(name):
    """URL segment for a display name. Two gateway entries carry spaces and a
    '+', so names can't go in a path as-is. Same rule rebuild_site_data.py uses
    for result filenames, so /badge/<slug>/ lines up with results/<slug>.json."""
    return (re.sub(r"[^A-Za-z0-9._-]+", "-", name).strip("-") or "unnamed").lower()


# Leagues are the board's type filter. flagship+emerging is its default view and
# ranks as one field; engine and infrastructure entries are each scored on their
# own profile set, so a framework's 100 is never set by an engine's or a proxy's
# result (and vice versa).
LEAGUES = [("flagship", "emerging"), ("engine",), ("experimental",),
           ("infrastructure",)]


def _lang_slug(lang):
    """URL segment for a language name. Not _slug(): that maps C, C# and C++ all
    onto "c", so a C# entry's badge would sit at .../h1-c.json. The punctuation
    is spelled out first, which is also how these read aloud."""
    s = lang.lower().replace("++", "pp").replace("#", "sharp")
    return re.sub(r"[^a-z0-9._-]+", "-", s).strip("-") or "unknown"


SCOPE_NAME = {"h1": "HTTP/1.1", "h2": "HTTP/2", "h3": "HTTP/3",
              "gw": "Gateway", "grpc": "gRPC", "ws": "WebSocket", "db": "Database"}

# The families the overall composite adds up (OVERALL_FAMS on the board).
OVERALL_SCOPES = ("h1", "h2", "h3", "grpc", "ws")

# The board's own default: view=composite, scope=h1, flagship+emerging, tuned
# shown, useMem and rescale off. Prerendering anything else would show a crawler
# a page no visitor lands on.
DEFAULT_SCOPE = "h1"

# The name as people type it: Search Console has "http arena" at twice the
# impressions of "httparena", and the one-word form does not contain the other.
SITE_ALT_NAME = "HTTP Arena"


def _faq_html(qa):
    """The questions as headings and paragraphs. Both halves are already escaped."""
    return "".join("<h3>%s</h3><p>%s</p>" % (q, a) for q, a in qa)


def _faq_text(html):
    """One answer as text. These are JSON strings, not markup: a <b> and an
    "&amp;" both reach the reader as themselves."""
    return _html.unescape(re.sub(r"<[^>]+>", "", html)).strip()


def _faq_node(url, qa):
    """FAQPage over the same pairs the page prints."""
    return {"@type": "FAQPage", "@id": url + "#faq",
            "mainEntity": [{"@type": "Question", "name": _faq_text(q),
                            "acceptedAnswer": {"@type": "Answer", "text": _faq_text(a)}}
                           for q, a in qa]}


# Standard/Tuned is a framework distinction. Engines and reverse proxies have no
# mode in meta.json, so nothing should claim one on their behalf.
MODE_TYPES = ("flagship", "emerging", "experimental")


def kind_has_mode(kind):
    return kind in MODE_TYPES


# A composite is only comparable inside the league it was taken in. Each league
# is normalized against its own leader, and the leagues do not all count the
# same profiles, so 1,644 among engines and 1,732 among frameworks are not two
# points on one scale: the engine with the lower number can be ahead on every
# test the two share (#1461). Every page below that orders, ranks or compares
# entries by composite therefore does it one league at a time.
#
# The grouping is LEAGUES, the fields the published ranks were taken in, and a
# league added there without a name here fails the build rather than quietly
# landing in somebody else's table.
_LEAGUE_NAME = {("flagship", "emerging"): "framework", ("engine",): "engine",
                ("experimental",): "experimental", ("infrastructure",): "infrastructure"}
LEAGUE_ORDER = [_LEAGUE_NAME[types] for types in LEAGUES]
_TYPE_LEAGUE = {t: _LEAGUE_NAME[types] for types in LEAGUES for t in types}

# The heading over a league's table and the first column of it, then the league
# and one entry of it as a sentence names them. {lang} is where a language goes
# when there is one to name: "experimental C frameworks", not "C experimental
# frameworks".
LEAGUE_HEAD = {"framework": "Frameworks", "engine": "Engines",
               "experimental": "Experimental frameworks",
               "infrastructure": "Reverse proxies and static-file servers"}
LEAGUE_COL = {"framework": "Framework", "engine": "Engine",
              "experimental": "Framework", "infrastructure": "Server"}
LEAGUE_MANY = {"framework": "{lang} web frameworks", "engine": "{lang} HTTP engines",
               "experimental": "experimental {lang} frameworks",
               "infrastructure": "{lang} reverse proxies and static-file servers"}
LEAGUE_ONE = {"framework": "{lang} web framework", "engine": "{lang} HTTP engine",
              "experimental": "experimental {lang} framework",
              "infrastructure": "{lang} reverse proxy or static-file server"}

# The leagues as the language pages name them, and why each has a table of its own.
LEAGUE_PLAIN = {"framework": "{lang} web frameworks", "engine": "{lang} HTTP servers and engines",
                "experimental": "experimental {lang} frameworks",
                "infrastructure": "{lang} web servers and reverse proxies"}
LEAGUE_WHY = {
    "engine": "The layer below a framework: they answer requests but leave routing and "
              "everything else to you. Interesting if you build your own stack.",
    "experimental": "Young or specialized projects that are not proven in production yet.",
    "infrastructure": "Ready-made servers you configure instead of program."}


def _league_plain(league, lang):
    return LEAGUE_PLAIN.get(league, "{lang} " + league + " entries").replace("{lang}", lang)


def _cap(text):
    return text[:1].upper() + text[1:]


def _league(kind):
    """The league an entry of this type is ranked in."""
    return _TYPE_LEAGUE.get(kind, kind)


# A type no league knows has no published rank, so it never reaches a ranking,
# but it can still sit in a picker. These keep such an entry from failing the
# build over a label.
def _league_head(league):
    return LEAGUE_HEAD.get(league, league.capitalize())


def _league_many(league, lang=""):
    """"Clojure HTTP engines", or "HTTP engines" where no language is named."""
    fmt = LEAGUE_MANY.get(league, "{lang} " + league + " entries")
    return " ".join(fmt.replace("{lang}", lang).split())


def _league_one(league, lang=""):
    fmt = LEAGUE_ONE.get(league, "{lang} " + league + " entry")
    return " ".join(fmt.replace("{lang}", lang).split())


def _and(items):
    """"a", "a and b", "a, b, and c" - the comma before the last "and" matters
    here, because one of the leagues has an "and" of its own in its name."""
    items = list(items)
    if len(items) < 3:
        return " and ".join(items)
    return ", ".join(items[:-1]) + ", and " + items[-1]


def _by_league(rows):
    """[(league, rows best first)] in league order, for rows that carry the
    entry's type second and its composite fourth. Leagues with no row are left
    out, and a type no league knows keeps a group of its own at the end."""
    groups = {}
    for r in rows:
        groups.setdefault(_league(r[1]), []).append(r)
    order = LEAGUE_ORDER + sorted(k for k in groups if k not in LEAGUE_ORDER)
    return [(k, sorted(groups[k], key=lambda r: -r[3])) for k in order if k in groups]


def _league_first(rows):
    """The same rows as one list: league by league, best first inside each."""
    return [r for _k, rs in _by_league(rows) for r in rs]


def _fw_url(fw):
    return "/frameworks/" + _slug(fw) + "/"


def _lang_url(lang):
    # Under lang/ rather than beside the entries: _lang_slug keeps C, C# and C++
    # apart, but a language and a framework could still want the same segment.
    return "/frameworks/lang/" + _lang_slug(lang) + "/"


# The cross-language comparison is addressed as lang=None, from the URL down
# through _compare_page and into the sitemap and llms.txt lists. One sentinel
# rather than a parallel set of functions: everything a language page does, the
# cross-language page does too, with different copy and a wider entry list.
COMPARE_ALL_SLUG = "all"


def _compare_url(lang):
    """`lang=None` is the comparison across every language."""
    return "/compare/" + (_lang_slug(lang) if lang else COMPARE_ALL_SLUG) + "/"
