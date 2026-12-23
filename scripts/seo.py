"""The words search results show: names people know, titles and descriptions.

The terms are the ones people search for, taken from Search Console and autocomplete.
Pure text: nothing in here reads a result."""
from __future__ import annotations

import json
from pathlib import Path

from site_common import (
    SITE_ALT_NAME, kind_has_mode, _league_first)

ROOT = Path(__file__).resolve().parent.parent


# entry -> [the name people know it by, what it is in one sentence, its website where
# meta.json has none]. For readers:
# an entry's own name and its description are written for the board, "aspnet-minimal"
# and how it was built. Entries that are not listed go by their own name.
FW_NAMES = json.loads((ROOT / "site" / "data" / "framework-names.json").read_text(encoding="utf-8"))

# meta.json's short language labels, spelled the way they are searched for.
SEO_LANG = {"JS": "JavaScript", "TS": "TypeScript"}

# A second name with searches of its own, mentioned once in the description.
SEO_LANG_ALIAS = {"C#": "C# (.NET)", "Go": "Go (Golang)"}

# The entries a visitor is likely to know, best known first. Named for recognition and never as a ranking; one that is no
# longer published drops out by itself (_seo_known).
SEO_KNOWN = {
    "D": ["vibe.d"],
    "F#": ["oxpecker"],
    "Julia": ["http.jl"],
    "Lua": ["lapis"],
    "Perl": ["mojolicious"],
    "Haskell": ["warp"],
    "Swift": ["humming-bird"],
    "Scala": ["http4s"],
    "C": ["nginx", "h2o", "mongoose"],
    "C#": ["aspnet-minimal", "fastendpoints",
           "servicestack"],
    "C++": ["drogon", "userver", "cinatra"],
    "Clojure": ["reitit", "http-kit", "pedestal"],
    "Elixir": ["phoenix-bandit", "plug-cowboy"],
    "Go": ["gin", "fiber", "echo", "chi"],
    "Java": ["spring-boot", "quarkus-jvm",
             "micronaut", "vertx"],
    "JS": ["express", "fastify", "koa"],
    "Kotlin": ["ktor", "http4k"],
    "PHP": ["swoole", "hyperf", "php-fpm"],
    "Python": ["django", "fastapi", "flask",
               "aiohttp"],
    "Ruby": ["rails", "sinatra", "hanami"],
    "Rust": ["actix", "axum", "rocket", "salvo"],
    "TS": ["hono-node", "bun", "nestjs", "elysia"],
}

# The languages a language is searched against, after Google autocomplete for
# "<language> vs" and "<language> performance vs". Any other gets Rust and Go.
SEO_LANG_PEERS = {
    "C": ("C++", "Rust"), "C#": ("Rust", "Java"), "C++": ("Rust", "C#"),
    "Clojure": ("Java", "Scala"), "D": ("C++", "Rust"), "Dart": ("Go", "JS"),
    "Elixir": ("Go", "Rust"), "Erlang": ("Elixir", "Go"), "F#": ("C#", "OCaml"),
    "Go": ("Rust", "Java"), "Haskell": ("Rust", "OCaml"), "Java": ("Rust", "Go"),
    "JS": ("Python", "Java"), "Julia": ("Python", "Rust"), "Kotlin": ("Java", "Go"),
    "Lua": ("Python", "JS"), "Luau": ("Lua", "Python"), "Mojo": ("Python", "Rust"),
    "OCaml": ("Haskell", "Rust"), "Perl": ("Python", "PHP"), "PHP": ("Python", "Go"),
    "Python": ("Rust", "Go"), "Ruby": ("Python", "Go"), "Rust": ("C++", "Go"),
    "Scala": ("Java", "Kotlin"), "Swift": ("Rust", "Go"), "TS": ("Python", "Rust"),
    "V": ("Rust", "Zig"), "Zig": ("Rust", "C"),
}

# Who a proxy is compared with, and an entry with no known company in its language.
SEO_KNOWN_PROXIES = ["nginx", "caddy", "varnish", "h2o"]
SEO_KNOWN_ANY = ["spring-boot", "express", "fastapi"]

# Beyond this Google cuts or rewrites nearly every title.
SEO_TITLE_MAX = 65


def _seo_lang(lang):
    return SEO_LANG.get(lang, lang)


def _seo_title(long, short):
    return long if len(long + " – HttpArena") <= SEO_TITLE_MAX else short


def _seo_known(known, published, fw="", limit=3):
    """The names out of `known` that have a page, without `fw` itself or the
    product it is a variant of."""
    return [_fw_name(x) for x in known
            if x in published and x != fw and x.lower() not in fw.lower()
            and _fw_name(x).split(" (")[0].lower() not in _fw_name(fw).lower()][:limit]


def _website(fw, m):
    """The project's own site: what its meta.json says, the names file otherwise."""
    return m.get("website") or (FW_NAMES.get(fw, ())[2:3] or [""])[0]


def _fw_name(fw):
    """The name people know an entry by, its own where none is given."""
    return FW_NAMES.get(fw, (fw,))[0]


def _fw_noun(kind, runs):
    """What to call an entry in its title: what it is, or the one protocol it runs."""
    if kind == "infrastructure":
        return "reverse proxy"
    families = {p["category"] for p, _c, _r in runs}
    if families == {"WebSocket"}:
        return "WebSocket server"
    if families == {"gRPC"}:
        return "gRPC server"
    return "web framework" if kind_has_mode(kind) else "HTTP server"


def _fw_seo(fw, kind, lang, runs, published):
    """(title, description) of a framework page."""
    noun, name = _fw_noun(kind, runs), _seo_lang(lang)
    # the language of a proxy is not what anyone looks it up by
    what = " ".join(x for x in ["" if kind == "infrastructure" else name, noun] if x)
    title = _seo_title(f"{fw} benchmark: {what} performance", f"{fw} benchmark: {what}")
    if kind == "infrastructure":
        peers = ", ".join(_seo_known(SEO_KNOWN_PROXIES, published, fw, 2)) + " and other web servers"
    elif noun in ("WebSocket server", "gRPC server"):
        peers = f"other {noun}s in {name} and other languages"
    else:
        near = _seo_known(SEO_KNOWN.get(lang, ()), published, fw, 2)
        peers = (", ".join(near) + f" and other {name} frameworks" if near else
                 ", ".join(_seo_known(SEO_KNOWN_ANY, published, fw)) + " and other web frameworks")
    return title, (f"How fast is {fw}? {SITE_ALT_NAME} performance benchmark of the {what}, "
                   f"compared to {peers}.")


def _lang_seo(lang, scopes, entries, siblings, updated=""):
    """(title, description) of a language page."""
    peers = ", ".join([_seo_lang(x) for x in SEO_LANG_PEERS.get(lang, ("Rust", "Go"))
                       if x in siblings])
    against = f"compared to {peers} and other languages." if peers else "compared to other languages."
    name, full = _seo_lang(lang), SEO_LANG_ALIAS.get(lang, _seo_lang(lang))
    n_fw = sum(1 for _fw, kind in entries if kind_has_mode(kind))
    ask = f"How fast is {name} on the web? {SITE_ALT_NAME} performance benchmark of "
    if len(entries) == 1:
        fw = entries[0][0]
        noun = "web framework" if n_fw else "HTTP server"
        return (_seo_title(f"{name} {noun} benchmark: {fw} performance",
                           f"{name} {noun} benchmark: {fw}"),
                f"{ask}the {name} {noun} {fw}, {against}")
    # Two frameworks make a comparison of frameworks. With fewer the page is
    # mostly engines or proxies, and says so.
    nouns = ("web frameworks" if n_fw > 1 else
             "web servers & frameworks" if n_fw else "HTTP servers")
    # "best rust web framework 2026" is what autocomplete offers for most languages.
    # The year is that of the results, so it is never ahead of them.
    year = " " + updated[:4] if updated else ""
    title = _seo_title(f"Fastest {name} {nouns}{year}: benchmark comparison",
                       f"Fastest {name} {nouns}{year}: benchmark")
    names = _seo_known(SEO_KNOWN.get(lang, ()), {fw for fw, _k in entries}, limit=2)
    if len(names) < 2:
        names += [_fw_name(r[0]) for rows in scopes.values() for r in _league_first(rows)]
        names = list(dict.fromkeys(names))[:2]
    many = "web frameworks" if n_fw > 1 and lang != "C" else "web servers"
    return title, f"{ask}{full} {many} like {' and '.join(names)}, {against}"
