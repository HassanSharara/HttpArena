"""rules.json, the rulebook http-arena.com/mcp serves: built from the docs, every rule citable."""

import json
import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import gen_leaderboard_data as g  # noqa: E402


def heading_ids():
    """Every doc id and the ids its headings get on the site."""
    ids = {}
    for p in g.DOCS.rglob("*.md"):
        rel = p.relative_to(g.DOCS)
        cur = "" if rel.parent.as_posix() == "." else rel.parent.as_posix()
        did = cur if p.name == "_index.md" else rel.with_suffix("").as_posix()
        # headings only: a comment line in a fenced code block is no heading
        body = re.sub(r"^```.*?^```", "", g._strip_frontmatter(p.read_text(encoding="utf-8")), flags=re.S | re.M)
        ids[did] = {g._slug(h) for h in re.findall(r"^#{1,6}\s+(.*?)\s*$", body, flags=re.M)}
    return ids


class RulebookTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.book = g.build_rulebook()

    def test_every_rule_has_one_id_that_links_to_its_heading(self):
        ids = heading_ids()
        seen = set()
        for page in self.book["pages"]:
            self.assertIn(page["scope"], g.RULE_SCOPES)
            for rule in page["rules"]:
                self.assertNotIn(rule["id"], seen)
                seen.add(rule["id"])
                path, _, anchor = rule["url"][len(g.SITE + "/docs/"):].partition("#")
                self.assertIn(path.strip("/"), ids, rule["url"])
                if anchor:
                    self.assertIn(anchor, ids[path.strip("/")], rule["url"])

    def test_the_rule_pages_cover_every_type_and_mode(self):
        scopes = {page["scope"] for page in self.book["pages"]}
        self.assertEqual(scopes, set(g.RULE_SCOPES))
        # which rules apply first, then the rules for every entry
        self.assertEqual([(p["key"], p["scope"]) for p in self.book["pages"][:2]],
                         [("implementation-rules", "all"), ("all-entries", "all")])

    def test_every_profile_states_its_rules_and_contract(self):
        self.assertEqual({p["id"] for p in self.book["profiles"]}, set(g.PROFILE_DOC))
        for profile in self.book["profiles"]:
            with self.subTest(profile=profile["id"]):
                for key in ("standard", "tuned", "engine"):
                    self.assertTrue(profile["rules"].get(key), f"no {key} rule")
                contract = "\n".join(s["markdown"] for s in profile["sections"] if s["page"] == "implementation" and s["contract"])
                self.assertTrue(contract.strip())
                self.assertNotIn("{{<", contract)
                # the box is the rules; the contract does not repeat it
                self.assertNotIn("**Standard:**", contract)

    def test_a_tuned_line_never_loosens_the_implementation(self):
        # tuned is configuration only (frameworks/tuned.md): its line of a box says that the code is
        # Standard's, or is Standard's line itself
        as_standard = re.compile(r"^The implementation is Standard's|implemented as Standard requires")
        # the four services as Standard has them, and a route nothing is tuned on
        in_their_own_words = {"production-stack", "spec"}
        for profile in self.book["profiles"] + [self.book["spec"]]:
            with self.subTest(profile=profile["id"]):
                standard, tuned = profile["rules"]["standard"], profile["rules"]["tuned"]
                if tuned != standard and profile["id"] not in in_their_own_words:
                    self.assertRegex(tuned, as_standard)

    def test_what_makes_a_framework_is_citable(self):
        ids = {rule["id"] for page in self.book["pages"] for rule in page["rules"]}
        for anchor in ("http-work", "tls-and-quic", "json", "the-framework-as-published", "coverage", "tiers", "completeness", "mode"):
            self.assertIn(f"frameworks#{anchor}", ids)

    def test_the_api_specs_link_to_the_rules_and_copy_none(self):
        # a copy drifts: the specs allowed any JSON library and custom frame parsers after the boxes did not
        for name in ("openapi.json", "openapi-gateway.json", "asyncapi.json"):
            text = (ROOT / "site" / "static" / name).read_text(encoding="utf-8")
            with self.subTest(spec=name):
                self.assertEqual(re.findall(r"\*\*(?:Standard|Tuned|Engine|Infrastructure):", text), [])
                self.assertIn("/implementation/)", text)

    def test_checks_say_whom_they_bind_and_cite_a_rule(self):
        checks = self.book["checks"]
        rules = {r["id"] for p in self.book["pages"] for r in p["rules"]} | {p["id"] for p in self.book["profiles"]}
        self.assertGreater(len(checks), 40)
        self.assertEqual({c["rule"] for c in checks} - rules, set())
        # every scope has some, and a line stays a line
        self.assertEqual({c["scope"] for c in checks}, set(g.RULE_SCOPES))
        self.assertEqual([c["id"] for c in checks if len(c["text"]) > 420], [])
        self.assertTrue(all(c["group"] and "Rule: [" not in c["text"] for c in checks))

    def test_a_check_that_binds_nobody_or_cites_nothing_ends_the_run(self):
        url = self.book["pages"][0]["rules"][0]["url"]
        for line in ("- **x** (everyone): T. Rule: [r](%s)" % url, "- **x** (framework on `nope`): T. Rule: [r](%s)" % url,
                     "- **x** (framework): T. Rule: [r](https://http-arena.com/none/)", "- **x** (framework): T."):
            with self.assertRaises(SystemExit):
                g._review_checks("## G\n\n" + line, self.book["pages"], self.book["profiles"])
        self.assertEqual(g._review_checks("intro\n\n## G\n\n- **x** (new framework on `json`): T. Rule: [r](%s)" % url,
                                          self.book["pages"], self.book["profiles"])[0]["profiles"], ["json"])

    def test_a_hackathon_entry_has_rules_of_its_own(self):
        self.assertEqual(self.book["hackathon"], {"test": "htcpcp", "url": g.SITE + "/hackathon/llms.txt"})
        self.assertNotIn("htcpcp", {p["id"] for p in self.book["profiles"]})

    def test_every_binding_rule_opens_with_its_rule(self):
        # the sentence a rule section opens with is its line in an entry's checklist (Review.cs): a
        # whole sentence, not the colon before a list, and short enough to scan
        for page in self.book["pages"]:
            for rule in page["rules"]:
                with self.subTest(rule=rule["id"]):
                    if page["index"]:
                        self.assertNotIn("check", rule)
                        continue
                    check = rule["check"]
                    self.assertRegex(check, r"[.!?]$", "a section opens with its rule, as a sentence")
                    self.assertLessEqual(len(check), 400)
                    self.assertNotIn("](", check)
                    self.assertNotIn("**", check)

    def test_profile_pages_are_cut_at_their_headings(self):
        ids = heading_ids()
        for profile in self.book["profiles"] + [self.book["spec"]]:
            with self.subTest(profile=profile["id"]):
                pages = {"implementation": profile["url"], "validation": profile["validationUrl"]}
                for section in profile["sections"]:
                    self.assertIn(section["level"], (0, 2, 3))
                    path = pages[section["page"]][len(g.SITE + "/docs/"):].strip("/")
                    self.assertEqual(section["url"], pages[section["page"]] + ("#" + section["anchor"] if section["anchor"] else ""))
                    if section["anchor"]:
                        self.assertIn(section["anchor"], ids[path])
                # what the profile is run and scored by, and how to run it, is no part of the contract
                for section in profile["sections"]:
                    if section["anchor"] in g.PROFILE_RUN_SECTIONS:
                        self.assertFalse(section["contract"], section["url"])
        json_validation = [s for s in next(p for p in self.book["profiles"] if p["id"] == "json")["sections"] if s["page"] == "validation"]
        self.assertIn("no-stale-answers", [s["anchor"] for s in json_validation])

    def test_every_link_is_absolute_and_lands_on_a_page_and_heading(self):
        ids = heading_ids()
        texts = [r["markdown"] for p in self.book["pages"] for r in p["rules"]]
        profiles = self.book["profiles"] + [self.book["spec"]]
        texts += ["\n".join([s["markdown"] for s in p["sections"]] + list(p["rules"].values())) for p in profiles]
        texts.append(self.book["review"]["markdown"])
        for text in texts:
            outside_code = re.sub(r"^```.*?^```", "", text, flags=re.S | re.M)
            for label, url in re.findall(r"(?<!!)\[([^\]]+)\]\(([^)\s]+)\)", outside_code):
                self.assertTrue(url.startswith(("https://", "http://", "mailto:")), f"{label}: {url}")
                if url.startswith(g.SITE + "/docs/"):
                    path, _, anchor = url[len(g.SITE + "/docs/"):].partition("#")
                    self.assertIn(path.strip("/"), ids, url)
                    if anchor:
                        self.assertIn(anchor, ids[path.strip("/")], url)

    def test_the_spec_route_has_its_rules_and_contract(self):
        spec = self.book["spec"]
        self.assertTrue(spec["url"].endswith("/docs/test-profiles/compliance/implementation/"))
        for key in ("standard", "tuned", "engine", "infrastructure"):
            self.assertTrue(spec["rules"].get(key), f"no {key} rule")

    def test_links_inside_code_are_left_alone(self):
        md = g._agent_md("See `[a](b)` and ``[c](d)`` and [e](/docs/f/).", "x", "x/y", {"f"})
        self.assertIn("`[a](b)`", md)
        self.assertIn("``[c](d)``", md)
        self.assertIn("[e](https://http-arena.com/docs/f/)", md)

    def test_the_benchmark_command_is_never_served(self):
        # pr-commands.yml starts a run on the command anywhere in a comment; an agent quoting the
        # rules must never quote it. The gRPC path and the database URL hold the word, not the command.
        text = json.dumps(self.book)
        self.assertEqual(re.findall(r"(?<![\w:/.])/benchmark\b(?!\.)", text), [])

    def test_scoped_and_reference_pages(self):
        pages = {p["key"]: p for p in self.book["pages"]}
        self.assertEqual(pages["static-files"]["profiles"], ["static-tls", "static-h2", "static-h3"])
        self.assertTrue(pages["meta-json"]["index"])
        self.assertFalse(pages["all-entries"]["index"])

    def test_meta_json_fields_come_from_its_page(self):
        keys = self.book["meta"]["keys"]
        for key in ("display_name", "type", "mode", "tests", "spec", "completeness", "maintainers"):
            self.assertIn(key, keys)
        self.assertEqual(self.book["meta"]["axes"], list(g.CMP_AXES))

    def test_the_review_procedure_is_there(self):
        self.assertTrue(self.book["review"]["url"].endswith("/docs/add-framework/reviewing/"))
        self.assertIn("## Writing findings", self.book["review"]["markdown"])

    def test_sections_split_at_h2_outside_code(self):
        md = "Intro.\n\n## One\n\nText.\n\n```\n## not a heading\n```\n\n## Two: it's\n\nMore."
        rules = g._rule_sections("page", "Page", md, "https://x/docs/page/")
        self.assertEqual([r["id"] for r in rules], ["page", "page#one", "page#two-it-s"])
        self.assertIn("## not a heading", rules[1]["markdown"])

    def test_a_rule_opens_with_a_sentence_of_plain_text(self):
        md = ("## Head\n\nUse the [framework's](https://x/) **own** `a. b` API, e.g. its router. "
              "Then more.\n\nNext paragraph.")
        self.assertEqual(g._opening_sentence(md), "Use the framework's own `a. b` API, e.g. its router.")
        # a section that opens with a list states no rule first
        self.assertEqual(g._opening_sentence("## Head\n\n- one\n- two"), "")
        # a list straight after the sentence ends it
        self.assertEqual(g._opening_sentence("## Head\n\nIt may adapt, not exploit. These:\n- one"), "It may adapt, not exploit.")

    def test_profile_sections_split_at_h2_and_h3_and_carry_the_run_out(self):
        md = ("Intro.\n\n## How it works\n\nText.\n\n```\n## not a heading\n```\n\n### Detail\n\nMore.\n\n"
              "## Scoring\n\nWeights.\n\n### The formula\n\nMath.\n\n## After\n\nEnd.")
        sections = g._page_sections("implementation", "https://x/docs/p/", md)
        self.assertEqual([(s["anchor"], s["level"], s["contract"]) for s in sections],
                         [("", 0, True), ("how-it-works", 2, True), ("detail", 3, True),
                          ("scoring", 2, False), ("the-formula", 3, False), ("after", 2, True)])
        self.assertIn("## not a heading", sections[1]["markdown"])
        self.assertEqual(sections[2]["url"], "https://x/docs/p/#detail")

    def test_shortcodes_are_written_out_and_links_made_absolute(self):
        body = ('{{< type-rules standard="S rule" tuned="T rule" engine="E rule" >}}\n\n'
                "See [Tuned](../frameworks/tuned/#what-is-allowed) and [the API](/openapi.json).\n\n"
                "```\n[kept](as/is)\n```")
        ids = {"add-framework/implementation-rules/frameworks/tuned"}
        md = g._agent_md(body, "add-framework/implementation-rules/engine", "add-framework/implementation-rules/engine", ids)
        self.assertIn("**Standard:** S rule", md)
        self.assertIn("(https://http-arena.com/docs/add-framework/implementation-rules/frameworks/tuned/#what-is-allowed)", md)
        self.assertIn("(https://http-arena.com/openapi.json)", md)
        self.assertIn("[kept](as/is)", md)


if __name__ == "__main__":
    unittest.main()
