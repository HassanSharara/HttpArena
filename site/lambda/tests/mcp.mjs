// Read-only checks of mcp/, the review rules over the Model Context Protocol:
//   node tests/mcp.mjs https://http-arena.com/
// It only calls tools that read, so it is safe against the live lambda.

const base = new URL(process.argv[2] ?? "http://localhost:8080/");
const endpoint = new URL("mcp", base);

let failed = 0;
let id = 0;

// what the biggest answers may weigh, in bytes, with room for the docs to grow: an agent pays for every
// word (docs/decisions.md). The checklist was 51 KB and the profile 16 KB when the tools printed whole
// pages. A tuned entry gets Tuned's line on a profile, and the checks for its code, which Standard binds.
// The checks replaced most of the rules' lines (12 KB for all of them) and are what makes a review measurable. Claude Code
// warns about an MCP answer of 10,000 tokens and cuts one off at 25,000, so no checklist goes past some 8,000.
const BUDGET_CHECKLIST = 32_000;
const BUDGET_CHECKLIST_TUNED = 32_000;
const BUDGET_PROFILE = 10_000;

async function rpc(method, params) {
    const response = await fetch(endpoint, {
        method: "POST",
        headers: { "Content-Type": "application/json", "Accept": "application/json, text/event-stream", "MCP-Protocol-Version": "2025-06-18" },
        body: JSON.stringify({ jsonrpc: "2.0", id: ++id, method, params }),
        signal: AbortSignal.timeout(20_000)
    });

    const text = await response.text();

    // an answer may come as one JSON document or as a server-sent event carrying it
    const json = text.trimStart().startsWith("{") ? text : text.split("\n").filter((l) => l.startsWith("data:")).map((l) => l.slice(5)).join("");

    return JSON.parse(json);
}

async function call(name, args) {
    const answer = await rpc("tools/call", { name, arguments: args });
    const result = answer.result ?? {};
    return { error: answer.error?.message ?? (result.isError ? result.content?.[0]?.text : null), text: result.content?.map((c) => c.text).join("\n") ?? "" };
}

async function check(name, run) {
    try {
        const problem = await run();
        console.log(`${problem ? "FAIL" : "ok  "} ${name}${problem ? `: ${problem}` : ""}`);
        if (problem) failed++;
    } catch (e) {
        console.log(`FAIL ${name}: ${e.message}`);
        failed++;
    }
}

const has = (text, ...parts) => parts.filter((p) => !text.includes(p)).map((p) => `no "${p}"`).join(", ") || null;

// the rule ids a checklist prints, each once
const idsOf = (text) => [...new Set([...text.matchAll(/`([a-z0-9-]+#[a-z0-9-]+)`/g)].map((m) => m[1]))];

const hasNot = (text, ...parts) => parts.filter((p) => text.includes(p)).map((p) => `"${p}" in it`).join(", ") || null;

// the ids search_rules answers, in order
const hitsOf = (text) => text.split("\n").filter((l) => l.startsWith("- `")).map((l) => l.slice(3, l.indexOf("`", 3)));

// the book the answers come from, to compare a profile's box with what entry_rules prints of it
const book = await (await fetch(new URL("rules.json", base))).json();
const line = (profile, key) => book.profiles.concat([book.spec]).find((p) => p.id === profile).rules[key];

const meta = JSON.stringify({
    display_name: "sample", language: "Go", engine: "net/http", type: "flagship", mode: "standard",
    description: "A sample entry.", repo: "https://github.com/example/sample", enabled: true,
    tests: ["baseline", "json-tls", "static-h2"], maintainers: ["someone"]
});

await check("it says who it is, what to call first, and to cite by link once", async () => {
    const answer = await rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "mcp.mjs", version: "1" } });
    return answer.result?.serverInfo?.name !== "http-arena" ? `server ${JSON.stringify(answer.result?.serverInfo)}`
        : has(answer.result.instructions ?? "", "review_guide first, once", "entry_rules once per entry", "Call profile only for", "Cite every finding by its rule's link");
});

await check("five tools, every one read only, each saying when to call it", async () => {
    const tools = (await rpc("tools/list", {})).result?.tools ?? [];
    const names = tools.map((t) => t.name).sort().join(",");
    if (names !== "entry_rules,profile,review_guide,rule,search_rules") return `tools ${names}`;
    if (!tools.every((t) => t.annotations?.readOnlyHint)) return "a tool that is not read only";
    const long = tools.find((t) => !t.description.startsWith("Call it") || t.description.length > 120);
    return long ? `${long.name}: ${long.description}` : null;
});

await check("review_guide is the reviewing page, with no footer", async () => {
    const { error, text } = await call("review_guide", {});
    return error ?? has(text, "Reviewing an Entry", "/docs/add-framework/reviewing/", "Violation", "Reclassify") ?? hasNot(text, "Rules as published from commit", "then profile for each");
});

await check("entry_rules is a checklist: each page's link once, a line per check and per rule without one, the box lines as they are, a verdict", async () => {
    const { error, text } = await call("entry_rules", { meta });
    if (error) return error;
    const allEntries = "### Every Entry (every entry): https://http-arena.com/docs/add-framework/implementation-rules/all-entries/\n";
    return has(text, `(rules of commit ${book.commit.slice(0, 12)})`, allEntries, "- `pinned-images`: ", " (`all-entries#build-from-pinned-sources`)\n",
               " (`standard#use-framework-level-apis`)\n", " (`frameworks#tls-and-quic`)\n", "- `frameworks#completeness`: ",
               "### Standard (framework entries; a tuned entry's code too): ", `- \`json-tls\`: ${line("json-tls", "standard")}\n`,
               "`completeness` is missing", "## Verdict", "Verdict: approve | changes | reclassify", "[Violation|Reclassify|Bug|Note] <rule-id> <file:line>",
               "[Violation, follow-up]")
        ?? hasNot(text, "**Rule**", "Its contract and what validation checks", "Rules as published from commit")
        ?? (text.split(allEntries).length === 2 ? null : "the page's link more than once");
});

await check("rule answers every id a checklist prints, whatever the entry", async () => {
    const entry = (fields) => JSON.stringify({ ...JSON.parse(meta), completeness: { routing: true, middleware: true, request: true, response: true }, ...fields });
    const checklists = await Promise.all([{ mode: "tuned" }, { type: "engine", mode: undefined }, { type: "infrastructure", mode: undefined }]
        .map((fields) => call("entry_rules", { meta: entry(fields) })));
    const ids = idsOf(checklists.map((c) => c.error ?? c.text).join("\n"));
    if (ids.length < 30) return `only ${ids.length} ids: ${ids.join(", ")}`;
    const answers = await Promise.all(ids.map(async (id) => ({ id, ...(await call("rule", { id })) })));
    return answers.filter((a) => a.error || !a.text.trim()).map((a) => `${a.id}: ${a.error ?? "empty"}`).join("; ") || null;
});

await check("entry_rules leaves the tuned rules out of a standard entry", async () => {
    const { text } = await call("entry_rules", { meta });
    return hasNot(text, "#what-tuned-relaxes", "frameworks/tuned/");
});

await check("entry_rules finds what is wrong in meta.json", async () => {
    const bad = JSON.stringify({ display_name: "x", type: "production", mode: "fast", tests: ["baseline", "nope", "baseline"], colour: "red" });
    const { error, text } = await call("entry_rules", { meta: bad });
    return error ?? has(text, "`colour` is not a field", "\"production\", which is none of", "\"nope\", which is no profile", "more than once", "`language` is missing");
});

await check("entry_rules gives an engine the engine rules and no completeness", async () => {
    const engine = JSON.stringify({ display_name: "e", language: "C", engine: "epoll", type: "engine", description: "d", repo: "r", enabled: true,
                                    tests: ["json-tls"], maintainers: ["m"], completeness: { routing: false } });
    const { error, text } = await call("entry_rules", { meta: engine });
    return error ?? hasNot(text, "#use-framework-level-apis") ?? has(text, "# e: engine entry", "### Engine (engine entries): ", "- `engine#rules`: ",
                                                                    `- \`json-tls\`: ${line("json-tls", "engine")}\n`, "graded for framework entries only");
});

await check("entry_rules holds an experimental entry to its mode, like every framework entry", async () => {
    const experimental = JSON.stringify({ display_name: "x", language: "Go", engine: "x", type: "experimental", mode: "standard", description: "d",
                                          repo: "r", enabled: true, tests: ["json-tls"], maintainers: ["m"], completeness: {} });
    const { error, text } = await call("entry_rules", { meta: experimental });
    if (error) return error;
    if (text.includes(line("json-tls", "engine"))) return "an engine rule bound";
    return has(text, "framework entry, experimental tier, standard mode", "- `framework-apis`: ", "- `frameworks#coverage`: ", `- \`json-tls\`: ${line("json-tls", "standard")}`);
});

await check("entry_rules holds a tuned entry to Standard's implementation and adds Tuned's configuration", async () => {
    const tuned = JSON.stringify({ display_name: "x", language: "Go", engine: "x", type: "flagship", mode: "tuned", description: "d",
                                   repo: "r", enabled: true, tests: ["json-tls"], maintainers: ["m"], completeness: {} });
    const { error, text } = await call("entry_rules", { meta: tuned });
    return error ?? has(text, "- `framework-apis`: ", "- `json-library`: ", "- `project-commits`: ", "A tuned entry's code is bound by each box's Standard line",
                        `- \`json-tls\`: ${line("json-tls", "tuned")}\n`)
        // what Tuned relaxes
        ?? hasNot(text, "- `settings-at-default`", "- `stable-versions`", "- `build-options`");
});

await check("entry_rules asks once about the scored profiles a framework entry misses of the families it enters", async () => {
    const partial = JSON.stringify({ display_name: "x", language: "Go", engine: "x", type: "emerging", mode: "standard", description: "d",
                                     repo: "r", enabled: true, tests: ["baseline-h2", "echo-ws"], maintainers: ["m"], completeness: { routing: false } });
    const { error, text } = await call("entry_rules", { meta: partial });
    return error ?? has(text.slice(text.indexOf("## About this entry"), text.indexOf("## Checks")), "HTTP/2 without static-h2, baseline-h2c, json-h2c; WebSocket without echo-ws-pipeline",
                        "says routing is not done")
        ?? (text.split("Coverage: ").length === 2 ? null : "more than one line on coverage");
});

await check("the checks fit the entry: its profiles, its type, and whether it is new", async () => {
    const [known, fresh] = await Promise.all([call("entry_rules", { meta }), call("entry_rules", { meta, isNew: true })]);
    return known.error ?? fresh.error ?? has(known.text, "- `static-handler`: ", "- `json-library`: ")
        ?? hasNot(known.text, "- `template-engine`", "- `websocket-api`", "- `json-compression`", "- `module-in-server`", "- `family-coverage`")
        ?? has(fresh.text, "- `family-coverage`: ");
});

await check("rule answers several ids at once, and says which it does not know", async () => {
    const { error, text } = await call("rule", { id: "all-entries#compute-every-response, nope, json#standard" });
    return error ?? has(text, "## Compute every response", "No rule 'nope'", "its box: ");
});

await check("entry_rules sends a hackathon entry to the hackathon's rules", async () => {
    const { error, text } = await call("entry_rules", { meta: JSON.stringify({ display_name: "my-teapot", language: "COBOL", tests: ["htcpcp"] }) });
    return error ?? has(text, "https://http-arena.com/hackathon/llms.txt", "rule(\"all-entries\")") ?? hasNot(text, "## Rules", "no profile", "`completeness`");
});

await check("entry_rules gives the /spec route's rule to an entry whose spec lists h1", async () => {
    const withSpec = JSON.stringify({ display_name: "x", language: "Go", engine: "x", type: "emerging", mode: "tuned", description: "d",
                                      repo: "r", enabled: true, tests: ["echo-ws"], spec: ["h1"], maintainers: ["m"] });
    const { error, text } = await call("entry_rules", { meta: withSpec });
    if (error) return error;
    if (text.includes("`completeness` is missing")) return "asks a WebSocket-only entry for completeness";
    return has(text, "- `spec` (the /spec route its compliance suites run against):\n  - Standard: ", "same listeners, parser and middleware as the benchmarked routes");
});

await check("entry_rules prints a line two profiles share once, under both", async () => {
    const grpc = JSON.stringify({ display_name: "x", language: "Go", engine: "x", type: "engine", description: "d",
                                  repo: "r", enabled: true, tests: ["unary-grpc", "unary-grpc-tls"], maintainers: ["m"] });
    const { error, text } = await call("entry_rules", { meta: grpc });
    return error ?? has(text, `- \`unary-grpc\`, \`unary-grpc-tls\`: ${line("unary-grpc", "engine")}\n`);
});

await check("profile and rule find the /spec route, and a profile by its link", async () => {
    const spec = await call("profile", { name: "spec" });
    const byLink = await call("rule", { id: "https://http-arena.com/docs/test-profiles/h1/json-tls/implementation/" });
    return spec.error ?? byLink.error ?? has(spec.text, "# Compliance (/spec) (`spec`)", "## Implementation guidelines") ?? has(byLink.text, "# JSON TLS (`json-tls`)");
});

await check("entry_rules refuses what is not JSON", async () => {
    const { error } = await call("entry_rules", { meta: "{ not json" });
    return error?.includes("not valid JSON") ? null : `answered ${error ?? "without an error"}`;
});

await check("profile answers the rules by type, the contract and the names of the validation checks", async () => {
    const { error, text } = await call("profile", { name: "json-tls" });
    return error ?? has(text, "**Standard:**", "**Tuned:**", "**Engine:**", "## Implementation guidelines: ", "### How it works", "## Validation: ", "port 8081",
                        "#serves-the-certificate-the-harness-mounted")
        ?? hasNot(text, "Parameters", "Running locally", "openssl s_client")
        // the way it says to read a check works
        ?? has(text, "rule(\"json-tls#<anchor>\")") ?? (await call("rule", { id: "json-tls#serves-the-certificate-the-harness-mounted" })).error;
});

await check("profile names the profiles when it does not know one", async () => {
    const { error } = await call("profile", { name: "no-such-profile" });
    return error?.includes("json-tls") ? null : `answered ${error ?? "without an error"}`;
});

await check("rule answers one rule by id, and by its link", async () => {
    const byId = await call("rule", { id: "standard#use-framework-level-apis" });
    const byLink = await call("rule", { id: "https://http-arena.com/docs/add-framework/implementation-rules/frameworks/standard/#use-framework-level-apis" });
    return byId.error ?? byLink.error ?? has(byId.text + byLink.text, "## Use framework-level APIs") ?? (byId.text === byLink.text ? null : "the two differ");
});

await check("rule answers a whole page by its key", async () => {
    const { error, text } = await call("rule", { id: "all-entries" });
    return error ?? has(text, "all-entries#compute-every-response", "all-entries#treat-every-request-the-same");
});

await check("rule answers a profile's rule for one type", async () => {
    const { error, text } = await call("rule", { id: "json#tuned" });
    return error ?? has(text, "**Tuned:**");
});

await check("rule says it does not know an id", async () => {
    const { error } = await call("rule", { id: "no-such-rule" });
    return error?.includes("search_rules") ? null : `answered ${error ?? "without an error"}`;
});

await check("search_rules ranks the static cache rule first for its own words", async () => {
    const { error, text } = await call("search_rules", { query: "cache disk" });
    const first = text.split("\n").find((l) => l.startsWith("- `"));
    return error ?? (first?.includes("static-files#the-cache-is-the-server-s-own-and-follows-the-disk") ? null : `first hit ${first}`);
});

await check("search_rules finds the /spec route and matches words, not their insides", async () => {
    const spec = await call("search_rules", { query: "compliance strictly" });
    const word = await call("search_rules", { query: "spec" });
    return spec.error ?? (hitsOf(spec.text).some((h) => h.startsWith("spec#")) ? null : "no hit on the /spec route")
        ?? (hitsOf(word.text).some((h) => h.startsWith("baseline")) ? "baseline matched on 'specific'" : null);
});

await check("search_rules finds the Standard library rule and the json box for json, and for json tuned", async () => {
    for (const [query, box] of [["json", "json#standard"], ["json tuned", "json#tuned"]]) {
        const { error, text } = await call("search_rules", { query });
        if (error) return error;
        const hits = hitsOf(text);
        const missing = ["standard#use-standard-libraries-and-drivers", box].filter((h) => !hits.includes(h));
        if (missing.length) return `"${query}" misses ${missing.join(", ")}`;
    }
    return null;
});

await check("search_rules ranks the rules that bind first, leaves validation out, and reaches a rule from another form of its word", async () => {
    const cache = hitsOf((await call("search_rules", { query: "cache" })).text);
    const unpinned = hitsOf((await call("search_rules", { query: "unpinned" })).text);
    const streaming = hitsOf((await call("search_rules", { query: "streaming" })).text);
    if (cache[0] !== "static-files#the-cache-is-the-server-s-own-and-follows-the-disk") return `cache: first hit ${cache[0]}`;
    if (cache.includes("baseline")) return "cache: matched baseline's validation";
    if (!unpinned.includes("all-entries#build-from-pinned-sources")) return `unpinned: ${unpinned.join(", ")}`;
    return streaming.includes("8gbit#standard") ? null : `streaming: ${streaming.join(", ")}`;
});

await check("search_rules finds the rule on what reviewers looked for, by the words they used", async () => {
    const wanted = {
        "PGO": "tuned#what-tuned-relaxes", "march native": "standard#settings-must-be-production-documented",
        "apt packages pinned": "all-entries#build-from-pinned-sources", "compiler": "all-entries#build-from-pinned-sources", "toolchain": "all-entries#build-from-pinned-sources",
        "unreleased commit": "tuned#what-tuned-relaxes", "unmerged commit": "tuned#what-tuned-relaxes", "precomputed": "all-entries#compute-every-response",
        "zero-copy": "standard#use-standard-libraries-and-drivers", "QUIC handshake": "frameworks#tls-and-quic"
    };
    const answers = await Promise.all(Object.entries(wanted).map(async ([query, rule]) => ({ query, rule, hits: hitsOf((await call("search_rules", { query })).text) })));
    return answers.filter((a) => !a.hits.includes(a.rule)).map((a) => `"${a.query}" misses ${a.rule}: ${a.hits.slice(0, 3).join(", ")}`).join("; ") || null;
});

await check("search_rules names the rules that hold most of the words where none holds them all, and says so where nothing does", async () => {
    const most = await call("search_rules", { query: "unpinned toolchain xyzzy" });
    const none = await call("search_rules", { query: "xyzzy" });
    return most.error ?? none.error ?? has(most.text, "Nothing holds every one of these words", "- `all-entries#build-from-pinned-sources`: Build from pinned sources (without: xyzzy)\n")
        ?? has(none.text, "Nothing holds this word", "leave the case open") ?? (hitsOf(none.text).length ? "hits for a word nothing holds" : null);
});

await check("search_rules answers a query of hyphens", async () => {
    const [bare, ending, among] = await Promise.all(["-", "---s", "- cache - disk"].map((query) => call("search_rules", { query })));
    return !bare.error?.includes("at least one word") ? `"-" answered ${bare.error ?? "without an error"}`
        : ending.error ?? (hitsOf(among.text)[0] === "static-files#the-cache-is-the-server-s-own-and-follows-the-disk" ? null : `first hit ${hitsOf(among.text)[0]}`);
});

await check("rule answers the section a link into a profile's page names, and the box for a link to the page", async () => {
    const section = await call("rule", { id: "https://http-arena.com/docs/test-profiles/gateway/gateway-h2/implementation/#cpu-allocation" });
    const check = await call("rule", { id: "https://http-arena.com/docs/test-profiles/h1/json/validation/#no-stale-answers" });
    const validation = await call("rule", { id: "https://http-arena.com/docs/test-profiles/h1/json-tls/validation/" });
    return section.error ?? check.error ?? validation.error
        ?? has(section.text, "(`gateway-64`)", "## CPU allocation") ?? has(check.text, "(`json`), Validation", "### No stale answers") ?? hasNot(check.text, "**Standard:**")
        ?? has(validation.text, "(`json-tls`)", "**Standard:**");
});

await check("rule finds a section without the slash before its anchor, and refuses an empty id", async () => {
    const { error, text } = await call("rule", { id: "https://http-arena.com/docs/add-framework/implementation-rules/frameworks/standard#static-files" });
    const empty = await call("rule", { id: " " });
    return error ?? has(text, "## Static files") ?? (empty.error?.includes("Give a rule") ? null : `empty id answered ${empty.error ?? "without an error"}`);
});

await check("a new profile is not counted yet", async () => {
    const { error, text } = await call("profile", { name: "json" });
    return error ?? has(text, "none yet: it is new");
});

await check("entry_rules splits problems from what to check, names reference pages, and binds the static rules only on a static profile", async () => {
    const plain = JSON.stringify({ display_name: "x", language: "Go", engine: "x", type: "emerging", mode: "standard", description: "d",
                                   repo: "https://github.com/someone/x", enabled: true, tests: ["echo-ws", "echo-ws-pipeline", "echo-ws-limited"], maintainers: ["someone"] });
    const { error, text } = await call("entry_rules", { meta: plain });
    if (error) return error;
    if (text.includes("#the-cache-is-the-server-s-own")) return "static rules bound without a static profile";
    return has(text, "## About this entry", "The tier: the pull request gives public evidence", "who owns `repo`", "Read the dependency manifest",
               "Rule: `standard#use-standard-libraries-and-drivers`", "Reference, for rule(id) where the review needs it: ", "`meta-json#fields`");
});

await check("the answers stay small: a checklist for the entry with the most profiles, and a profile without the author's sections", async () => {
    // plod, an experimental framework running nearly every profile; its box lines alone are some 12 KB, as the docs state them
    const plod = JSON.stringify({ display_name: "plod", language: "Goose", engine: "goose-http", type: "experimental", mode: "standard",
                                  completeness: { routing: true, middleware: true, request: true, response: true }, description: "d",
                                  repo: "https://github.com/kaitk/plod", enabled: true, spec: ["h1", "h2", "h3", "ws"], maintainers: ["kaitk"],
                                  tests: ["baseline", "limited-conn", "latency-1m", "latency-10k", "connections-1m", "async", "async-db", "fortunes", "json",
                                          "json-comp", "json-tls", "8gbit", "static-tls", "baseline-h2", "static-h2", "baseline-h2c", "json-h2c", "unary-grpc",
                                          "unary-grpc-tls", "baseline-h3", "static-h3", "echo-ws", "echo-ws-pipeline", "echo-ws-limited", "gateway-64",
                                          "gateway-h3", "production-stack"] });
    const checklist = await call("entry_rules", { meta: plod });
    const tuned = await call("entry_rules", { meta: JSON.stringify({ ...JSON.parse(plod), mode: "tuned" }) });
    const json = await call("profile", { name: "json" });
    const bytes = (text) => new TextEncoder().encode(text).length;
    if (checklist.error ?? tuned.error ?? json.error) return checklist.error ?? tuned.error ?? json.error;
    if (bytes(checklist.text) > BUDGET_CHECKLIST) return `entry_rules for plod is ${bytes(checklist.text)} bytes`;
    if (bytes(tuned.text) > BUDGET_CHECKLIST_TUNED) return `entry_rules for a tuned plod is ${bytes(tuned.text)} bytes`;
    return bytes(json.text) > BUDGET_PROFILE ? `profile json is ${bytes(json.text)} bytes` : null;
});

await check("review_guide leaves out the part written for people setting an agent up", async () => {
    const { error, text } = await call("review_guide", {});
    return error ?? (text.includes("## With an agent") ? "the setup section is in it" : null);
});

await check("no tool answer holds the benchmark command", async () => {
    const answers = await Promise.all([call("review_guide", {}), call("entry_rules", { meta }), call("profile", { name: "unary-grpc" }), call("rule", { id: "meta-json" })]);
    const bad = answers.map((a) => a.text.match(/(?<![\w:/.])\/benchmark\b(?!\.)/)).filter(Boolean);
    return bad.length ? `found ${bad[0][0]}` : null;
});

process.exit(failed ? 1 : 0);
