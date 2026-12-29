// mcp/: the rules, for agents reviewing a pull request to HttpArena, over the Model Context
// Protocol (GenHTTP's Mcp module). With Claude Code:
//
//   claude mcp add --transport http http-arena https://http-arena.com/mcp
//
// The rules are the Knowledge Base. scripts/gen_leaderboard_data.py writes them into the site as
// rules.json: each rule page cut at its `##` headings, with the sentence each rule opens with;
// every profile's rules by type and mode, and its Implementation Guidelines and Validation page cut
// at their headings; the /spec route's; the review procedure (add-framework/reviewing/); the checks
// that test the rules (add-framework/review-checks/); and what meta.json may hold. The publish workflow puts it online with the rest of the site. Nothing here
// holds a rule of its own, so a rule changes in the docs and reaches agents with the next publish,
// with no version of this lambda saved for it.
//
// An agent pays for every word it is sent, so the answers are short: entry_rules is a checklist, the
// checks that bind the entry and a line per rule that no check tests, and the full text of a rule, a
// section or a profile is one call away. A page can bind only the entries running some profiles (rules_profiles), and a page of
// reference is named rather than listed (rules_index). rules.json is read once per publish that
// changes it: the book is kept with the SHA-256 of the file it came from.
//
//   review_guide          first, once: the procedure
//   entry_rules(meta)     once per entry: the checklist
//   rule(id)              the full text of one rule or of several, to settle or cite a check
//   profile(name)         only for a contract in doubt or code the pull request changes
//   search_rules(query)   a pattern no rule of the checklist covers

using System.ComponentModel.DataAnnotations;
using System.Text.RegularExpressions;

/// <summary>The rules as published. Spec is the /spec route's contract, which the compliance suites run against.</summary>
public sealed record Book(string Site, string Commit, RuleSection Review, RulePage[] Pages, ProfileRules[] Profiles, ProfileRules Spec, MetaFields Meta)
{
    /// <summary>The December Hackathon's test, and where its rules are.</summary>
    public HackathonTest Hackathon { get; init; }

    /// <summary>The checks that test the rules; none in a rules.json from before there were any.</summary>
    public ReviewCheck[] Checks { get; init; } = [];

    /// <summary>Every profile, and the /spec route.</summary>
    public IEnumerable<ProfileRules> AllProfiles => Profiles.Append(Spec);

    public string ShortCommit => Commit.Length > 12 ? Commit[..12] : Commit;

    /// <summary>A profile, or the /spec route, by its id or a link to its Implementation Guidelines or Validation page; null where there is none.</summary>
    public ProfileRules Find(string wanted)
    {
        var (page, _) = Split(wanted);

        return AllProfiles.FirstOrDefault(p => p.Id == wanted)
               ?? AllProfiles.FirstOrDefault(p => Split(p.Url).Page == page || (!string.IsNullOrEmpty(p.ValidationUrl) && Split(p.ValidationUrl).Page == page));
    }

    /// <summary>The link of a rule, by its id; null where the book has no such rule.</summary>
    public string LinkOf(string id) => Pages.SelectMany(p => p.Rules).FirstOrDefault(r => r.Id == id)?.Url;

    /// <summary>A link as the page it names and the anchor on it: the site's address, the slash before the anchor and a trailing slash all optional.</summary>
    public (string Page, string Anchor) Split(string link)
    {
        var text = link.Trim();

        if (text.StartsWith(Site, StringComparison.OrdinalIgnoreCase))
        {
            text = text[Site.Length..];
        }

        var hash = text.IndexOf('#');

        return ((hash >= 0 ? text[..hash] : text).TrimEnd('/'), hash >= 0 ? text[(hash + 1)..] : "");
    }
}

/// <summary>
/// A page of rules, and whom they bind: all, framework, standard, tuned, engine or infrastructure. Profiles, when it names
/// any, narrows that to the entries running one of them; Index marks a page of reference that entry_rules names rather than lists.
/// </summary>
public sealed record RulePage(string Key, string Title, string Scope, string Url, string[] Profiles, bool Index, RuleSection[] Rules);

/// <summary>One rule: a `##` section of its page (or the text above the first), as Markdown.</summary>
public sealed record RuleSection(string Id, string Title, string Url, string Markdown)
{
    /// <summary>The sentence the rule opens with, which states it: its line in a checklist. A page of reference has none.</summary>
    public string Check { get; init; }

    /// <summary>What follows the # of its id, "" for the text above a page's first heading.</summary>
    public string Anchor => Id.IndexOf('#') is var hash and >= 0 ? Id[(hash + 1)..] : "";
}

/// <summary>A profile; New is a profile at weight 0 while it is new, which no composite counts yet.</summary>
public sealed record ProfileRules(string Id, string Label, string Blurb, string Category, string Family, string FamilyLabel, Scoring Scored, bool New, string Url,
                                  Dictionary<string, string> Rules, string ValidationUrl)
{
    /// <summary>Its Implementation Guidelines, the box taken out, then its Validation page, each cut at its headings.</summary>
    public ProfileSection[] Sections { get; init; } = [];
}

/// <summary>
/// A part of a profile's page ("implementation" or "validation"): a `##` or `###` section (Level 2 or 3), or the text above
/// the first heading (Level 0). One on how the profile is run or scored is no part of the Contract, and profile() leaves it out.
/// </summary>
public sealed record ProfileSection(string Page, string Anchor, int Level, string Title, string Url, string Markdown, bool Contract);

/// <summary>Which leagues count a profile in their composite.</summary>
public sealed record Scoring(bool Framework, bool Engine, bool Infrastructure);

/// <summary>A test that is no profile of the board, and the page with its rules.</summary>
public sealed record HackathonTest(string Test, string Url);

/// <summary>How to test a rule: whom it binds (a scope as a page has it, but "standard" is standard mode alone here), only a
/// new entry where New is set, only entries running one of Profiles where it names any, and the id of the rule.</summary>
public sealed record ReviewCheck(string Id, string Group, string Scope, bool New, string[] Profiles, string Rule, string Text);

/// <summary>What meta.json may hold.</summary>
public sealed record MetaFields(string[] Types, string[] FrameworkTypes, string[] Modes, string[] Axes, string[] Spec, string[] Keys, string Url);

/// <summary>Something entry_rules says about a meta.json, and the id of the rule behind it, where one is.</summary>
public sealed record Finding(string Text, string Rule = null);

public static class Review
{
    private const string Instructions =
        "Rules for reviewing pull requests to HttpArena (github.com/http-arena/HttpArena) that add or change a benchmark entry. " +
        "Call review_guide first, once. Then call entry_rules once per entry, with its meta.json: the checks that bind it, each to be answered with a file and line. " +
        "Read the full text of a rule with rule(id), several at once if need be, before you report a violation of it. Call profile only for a profile whose code the pull request adds or changes, or whose contract is in doubt. " +
        "Cite every finding by its rule's link. Where the rules leave a case open, say so instead of deciding it. " +
        "Never write a slash followed by the word benchmark in a pull request comment: the repository starts a benchmark run on that text anywhere in a comment, " +
        "so quote the gRPC path benchmark.BenchmarkService/GetSum and the database URL without the slash in front.";

    public static IHandlerBuilder Create(SiteStore site)
        => Tools.Create()
                .Server("http-arena", "1.0.0", "HttpArena review rules")
                .Instructions(Instructions)
                .Add(new ReviewTools(new Rulebook(site)));
}

/// <summary>rules.json of the site online, read again when a publish changes what it holds.</summary>
public sealed class Rulebook(SiteStore site)
{
    private const string RulesFile = "rules.json";

    private sealed record Loaded(string Sha256, Book Book);

    private volatile Loaded _loaded;

    public async ValueTask<Book> GetAsync()
    {
        var sha256 = site.Sha256Of(RulesFile) ?? throw NotOnline();

        if (_loaded is { } loaded && loaded.Sha256 == sha256)
        {
            return loaded.Book;
        }

        var file = await site.OpenAsync(RulesFile) ?? throw NotOnline();

        await using var content = await file.Resource.GetContentAsync();

        var book = await Serializer.Json.DeserializeAsync<Book>(content)
                   ?? throw new ProviderException(ResponseStatus.ServiceUnavailable, "The site's rules.json is empty.");

        _loaded = new Loaded(sha256, book);

        return book;
    }

    private static ProviderException NotOnline() => new(ResponseStatus.ServiceUnavailable, "The rules are not online: the site published last has no rules.json.");
}

public sealed class ReviewTools(Rulebook rulebook)
{
    private const int MaxResults = 30;

    // the documents search_rules names where none holds every word: the best of them say where to look
    private const int MaxPartial = 10;

    // how many rules one call of rule answers
    private const int MaxRules = 8;

    // a word's hits in a body count up to this many: a long page saying it often is no better a match
    private const int MaxBodyHits = 3;

    // the part of the review page written for people setting an agent up, which an agent already connected does not need
    private const string ForPeople = "\n## With an agent";

    // where a Markdown link goes, which search_rules does not read: every link of the docs holds "implementation-rules" or "test-profiles"
    private static readonly Regex LinkTarget = new(@"\]\([^)\s]+\)");

    private const string Verdict = "Verdict: approve | changes | reclassify\n" +
                                   "Then the ids of the checks that failed or stayed open; every other check passed or does not apply.\n" +
                                   "Then a line per finding: [Violation|Reclassify|Bug|Note] <rule-id> <file:line>: <what the code does> → <what resolves it>\n" +
                                   "One already on main that the pull request neither adds nor touches holds nothing back: [Violation, follow-up]\n";

    [Tool(ReadOnly = true, Idempotent = true)]
    [Summary("Call it first, once: the review procedure.")]
    public async ValueTask<string> ReviewGuide()
    {
        var book = await rulebook.GetAsync();

        var procedure = book.Review.Markdown;
        var cut = procedure.IndexOf(ForPeople, StringComparison.Ordinal);

        var text = new StringBuilder();

        text.Append("# ").Append(book.Review.Title).Append(": ").Append(book.Review.Url).Append("\n\n");
        text.Append(cut >= 0 ? procedure[..cut].TrimEnd() : procedure).Append("\n\n");
        text.Append("Next: entry_rules with the entry's meta.json.\n");

        return text.ToString();
    }

    [Tool(ReadOnly = true, Idempotent = true)]
    [Summary("Call it once per entry, with its meta.json: the checklist.")]
    public async ValueTask<string> EntryRules([Summary("The entry's frameworks/<name>/meta.json, as it is in the pull request"), MaxLength(65536)] string meta,
                                              [Summary("true when the pull request adds the entry: some rules bind new entries only")] bool isNew = false)
    {
        var book = await rulebook.GetAsync();

        JsonData root;

        try
        {
            root = Serializer.Json.Parse(meta);
        }
        catch (Exception e)
        {
            throw new ProviderException(ResponseStatus.BadRequest, $"meta.json is not valid JSON: {e.Message}");
        }

        if (!root.IsObject)
        {
            throw new ProviderException(ResponseStatus.BadRequest, "meta.json has to be a JSON object.");
        }

        if (book.Hackathon is { } hackathon && root["tests"] is { IsArray: true } tests && tests.Items.Any(t => t.AsString() == hackathon.Test))
        {
            return $"A December Hackathon entry follows the hackathon's rules, {hackathon.Url}, and the rules for every entry, rule(\"all-entries\"): where the two differ, as on code sent compiled, the hackathon's hold. No other rule here binds it.\n";
        }

        var entry = Declared.Read(root, Declared.NamesIn(meta), book, out var problems, out var checks);

        var text = new StringBuilder();

        text.Append("# ").Append(entry.Name ?? "(no display_name)").Append(": ").Append(entry.Describe(book))
            .Append(" (rules of commit ").Append(book.ShortCommit).Append(")\n\n");

        text.Append("## Problems in meta.json\n\n");

        if (problems.Count == 0)
        {
            text.Append("None in the file itself.\n\n");
        }
        else
        {
            AppendFindings(text, problems, book);
        }

        text.Append("## About this entry\n\n");
        text.Append("- Whether its type, mode and completeness fit the code: settle this first, as the wrong type means the wrong checks.\n");
        AppendFindings(text, checks, book);

        var covered = AppendChecks(text, entry, isNew, book);

        AppendChecklist(text, entry, covered, book);
        AppendBoxes(text, entry, book);

        text.Append("## Verdict\n\n").Append(Verdict);

        return text.ToString();
    }

    [Tool(ReadOnly = true, Idempotent = true)]
    [Summary("Call it only for a profile whose contract is in doubt, or whose code the pull request adds or changes.")]
    public async ValueTask<string> Profile([Summary("The profile's id, as meta.json lists it in tests: json-tls, static-h2, async-db ... - or spec, for the /spec route the compliance suites run against"), MaxLength(512)] string name)
    {
        var book = await rulebook.GetAsync();

        var profile = book.Find(name.Trim())
                      ?? throw new ProviderException(ResponseStatus.NotFound, $"No profile '{name}'. The profiles: {string.Join(", ", book.Profiles.Select(p => p.Id))}, and spec for the /spec route.");

        var text = new StringBuilder();

        text.Append("# ").Append(profile.Label).Append(" (`").Append(profile.Id).Append("`), ").Append(profile.Category)
            .Append(": counted for ").Append(Leagues(profile)).Append("\n\n");
        text.Append(profile.Blurb).Append("\n\n");

        text.Append("## Rules by type and mode\n\n");
        AppendTypeRules(text, profile);

        text.Append("## Implementation guidelines: ").Append(profile.Url).Append("\n\n");

        foreach (var section in profile.Sections.Where(s => s.Page == "implementation" && s.Contract))
        {
            text.Append(Demote(section.Markdown, 1)).Append("\n\n");
        }

        var validation = profile.Sections.Where(s => s.Page == "validation").ToList();

        if (validation.Count > 0)
        {
            text.Append("## Validation: ").Append(profile.ValidationUrl).Append("\n\n");

            // a check is a heading with none below it
            var named = validation.Where((s, i) => s.Level > 0 && s.Contract && !(i + 1 < validation.Count && validation[i + 1].Level > s.Level))
                                  .Select(s => "#" + s.Anchor)
                                  .ToList();

            if (named.Count > 0)
            {
                text.Append("Checks, each read with rule(\"").Append(profile.Id).Append("#<anchor>\"): ").Append(string.Join(", ", named)).Append(".\n");
            }
            else
            {
                // a page without headings: what it opens with
                text.Append(validation[0].Markdown.Split("\n\n")[0]).Append('\n');
            }
        }

        return text.ToString();
    }

    [Tool(ReadOnly = true, Idempotent = true)]
    [Summary("Call it for a rule's full text, to settle or cite a check. Takes several ids at once.")]
    public async ValueTask<string> Rule([Summary("A rule's id or link as entry_rules gives it (standard#use-framework-level-apis), a page's key (all-entries), a profile's id for its box (json, or json#tuned for one line), or a link into a profile's pages. Several, up to 8, with commas between them"), MaxLength(1024)] string id)
    {
        var book = await rulebook.GetAsync();

        var ids = id.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Distinct().ToList();

        if (ids.Count <= 1)
        {
            return Lookup(book, ids.FirstOrDefault() ?? "");
        }

        if (ids.Count > MaxRules)
        {
            throw new ProviderException(ResponseStatus.BadRequest, $"Give at most {MaxRules} ids at once.");
        }

        var texts = ids.Select(one =>
        {
            // one id that is wrong does not cost the others
            try
            {
                return Lookup(book, one).TrimEnd();
            }
            catch (ProviderException e)
            {
                return e.Message;
            }
        });

        return string.Join("\n\n---\n\n", texts) + "\n";
    }

    private static string Lookup(Book book, string wanted)
    {

        if (wanted.Length == 0)
        {
            throw new ProviderException(ResponseStatus.BadRequest, "Give a rule's id or link, a page's key, or a profile's id.");
        }

        if (wanted.Contains("://", StringComparison.Ordinal) || wanted.StartsWith('/'))
        {
            var (page, anchor) = book.Split(wanted);

            if (book.Pages.FirstOrDefault(p => book.Split(p.Url).Page == page) is { } rulePage)
            {
                if (rulePage.Rules.FirstOrDefault(r => anchor.Length > 0 && r.Anchor == anchor) is { } section)
                {
                    return Found(rulePage, section);
                }

                return WholePage(rulePage, anchor.Length > 0 ? $"It has no rule at #{anchor}, so here is the whole page.\n\n" : "");
            }

            if (book.Find(wanted) is { } linked)
            {
                var on = book.Split(linked.Url).Page == page ? "implementation" : "validation";

                if (anchor.Length > 0 && linked.Sections.Any(s => s.Page == on && s.Anchor == anchor))
                {
                    return Section(linked, on, anchor);
                }

                return Box(linked, null, anchor.Length > 0 ? $"Its page has no section #{anchor}, so here is its box.\n\n" : "");
            }
        }
        else
        {
            foreach (var page in book.Pages)
            {
                if (page.Key == wanted)
                {
                    return WholePage(page, "");
                }

                if (page.Rules.FirstOrDefault(r => r.Id == wanted) is { } section)
                {
                    return Found(page, section);
                }
            }

            var parts = wanted.Split('#', 2);

            if (book.Find(parts[0]) is { } profile)
            {
                if (parts.Length == 1)
                {
                    return Box(profile, null, "");
                }

                if (profile.Rules.ContainsKey(parts[1]))
                {
                    return Box(profile, parts[1], "");
                }

                // a section by its anchor, its Implementation Guidelines' before its Validation's
                if (profile.Sections.FirstOrDefault(s => s.Anchor == parts[1]) is { } part)
                {
                    return Section(profile, part.Page, part.Anchor);
                }

                return Box(profile, null, $"Its box has no {parts[1]} line and its pages no such section, so here is its box.\n\n");
            }
        }

        var near = book.Pages.SelectMany(p => p.Rules)
                       .Where(r => r.Id.Contains(wanted, StringComparison.OrdinalIgnoreCase) || r.Title.Contains(wanted, StringComparison.OrdinalIgnoreCase))
                       .Take(5)
                       .Select(r => r.Id)
                       .ToList();

        throw new ProviderException(ResponseStatus.NotFound,
                                    $"No rule '{wanted}'. " + (near.Count > 0 ? $"Close: {string.Join(", ", near)}. " : "") +
                                    "Ids look like standard#use-framework-level-apis; search_rules finds rules by word.");
    }

    [Tool(ReadOnly = true, Idempotent = true)]
    [Summary("Call it for a pattern no rule of the checklist covers.")]
    public async ValueTask<string> SearchRules([Summary("Words a rule holds, such as: cache static disk"), MaxLength(200)] string query)
    {
        var book = await rulebook.GetAsync();

        var words = query.ToLowerInvariant().Split((char[])null, StringSplitOptions.RemoveEmptyEntries)
                         .Where(w => w.Any(char.IsLetterOrDigit)).DistinctBy(Stem).ToArray();

        if (words.Length == 0)
        {
            throw new ProviderException(ResponseStatus.BadRequest, "Give at least one word to look for.");
        }

        // the documents that hold every word; where none does, those that hold the most of them, half at least
        var found = Documents(book).Select((d, order) => Match(d, order, words)).Where(h => h.Missing.Length * 2 <= words.Length).ToList();
        var complete = found.Any(h => h.Missing.Length == 0);

        var hits = found.Where(h => !complete || h.Missing.Length == 0)
                        .OrderBy(h => h.Missing.Length)
                        .ThenBy(h => h.Document.Rank)
                        .ThenByDescending(h => h.Score)
                        .ThenBy(h => h.Order)
                        .Take(complete ? MaxResults : MaxPartial)
                        .ToList();

        var text = new StringBuilder();

        text.Append("# Rules matching \"").Append(query.Trim()).Append("\"\n\n");

        if (hits.Count == 0)
        {
            text.Append("Nothing holds ").Append(words.Length == 1 ? "this word" : "even half of these words")
                .Append(". The rules may use other words for it, or leave the case open: then the review says so rather than deciding it.\n");
            return text.ToString();
        }

        text.Append(complete ? "The rules that bind come first, then the profiles' pages and the pages of reference; rule(id) reads one.\n\n"
                             : "Nothing holds every one of these words. These hold the most of them; rule(id) reads one.\n\n");

        foreach (var (document, _, _, missing) in hits)
        {
            text.Append("- `").Append(document.Id).Append("`: ").Append(document.Title)
                .Append(missing.Length > 0 ? $" (without: {string.Join(", ", missing)})" : "").Append('\n');
        }

        return text.ToString();
    }

    /// <summary>Something search_rules looks in: Rank 0 binds, 1 is a profile's contract, 2 a page of reference.</summary>
    private sealed record Document(string Id, string Title, string Body, int Rank);

    /// <summary>A document as a query finds it: its place among all of them, how well it matches, and the words it does not hold.</summary>
    private sealed record Hit(Document Document, int Order, int Score, string[] Missing);

    /// <summary>
    /// The rules, every line of every profile's box under the type it binds, the sections of every profile's contract, and the
    /// pages of reference. Validation says how a rule is tested, and its words would bury the rule, so it is left out.
    /// </summary>
    private static IEnumerable<Document> Documents(Book book)
    {
        foreach (var rule in book.Pages.Where(p => !p.Index).SelectMany(p => p.Rules))
        {
            yield return new(rule.Id, rule.Title, rule.Markdown, 0);
        }

        // a profile page shared by two profiles (gRPC's) is one document, under the first of them
        var profiles = book.AllProfiles.GroupBy(p => p.Url).Select(g => g.First()).ToList();

        foreach (var profile in profiles)
        {
            foreach (var (key, line) in profile.Rules)
            {
                yield return new($"{profile.Id}#{key}", $"{profile.Label} box: {key}", line, 0);
            }
        }

        foreach (var profile in profiles)
        {
            foreach (var section in profile.Sections.Where(s => s.Page == "implementation" && s.Contract && s.Level > 0))
            {
                yield return new($"{profile.Id}#{section.Anchor}", $"{profile.Label}: {section.Title}", section.Markdown, 1);
            }
        }

        foreach (var rule in book.Pages.Where(p => p.Index).SelectMany(p => p.Rules))
        {
            yield return new(rule.Id, rule.Title, rule.Markdown, 2);
        }
    }

    /// <summary>Which of the words the document holds, each at the start of a word; a hit in the title counts ten, the body's count up to <see cref="MaxBodyHits"/>.</summary>
    private static Hit Match(Document document, int order, string[] words)
    {
        var title = document.Title + " " + document.Id;
        var body = LinkTarget.Replace(document.Body, "]");

        // "precomputed" finds "pre-computed", and the other way round
        var joinedTitle = Joined(title);
        var joinedBody = Joined(body);

        var score = 0;
        var missing = new List<string>();

        foreach (var word in words)
        {
            var stem = Stem(word);
            var points = Points(title, body, stem);

            if (points == 0)
            {
                points = Points(joinedTitle, joinedBody, Joined(stem));
            }

            if (points == 0)
            {
                missing.Add(word);
            }

            score += points;
        }

        return new(document, order, score, [.. missing]);
    }

    private static int Points(string title, string body, string stem) => Count(title, stem) * 10 + Math.Min(Count(body, stem), MaxBodyHits);

    private static string Joined(string text) => text.Replace("-", "");

    /// <summary>A word without the ending -ing, -ed or -s, so that "streaming" finds "streamed" and "caches" finds "cache".</summary>
    private static string Stem(string word)
        => word.Length > 5 && word.EndsWith("ing", StringComparison.Ordinal) ? word[..^3]
           : word.Length > 4 && word.EndsWith("ed", StringComparison.Ordinal) ? word[..^2]
           : word.Length > 3 && word.EndsWith('s') && !word.EndsWith("ss", StringComparison.Ordinal) ? word[..^1]
           : word;

    /// <summary>How often the text holds the word as a word of its own, or with a short ending: "cache" counts in
    /// "caches" and "cached", "spec" in "/spec" but not in "specific", "json" in "JSON" but not in "meta.json".</summary>
    private static int Count(string text, string word)
    {
        const int MaxEnding = 3;

        // what is left of "-" without its hyphens: the search below would find it everywhere, for ever
        if (word.Length == 0)
        {
            return 0;
        }

        var count = 0;

        for (var at = text.IndexOf(word, StringComparison.OrdinalIgnoreCase); at >= 0; at = text.IndexOf(word, at + word.Length, StringComparison.OrdinalIgnoreCase))
        {
            if (at > 0 && (char.IsLetterOrDigit(text[at - 1]) || (text[at - 1] == '.' && at > 1 && char.IsLetterOrDigit(text[at - 2]))))
            {
                continue;
            }

            var end = at + word.Length;
            var ending = 0;

            while (end + ending < text.Length && char.IsLetterOrDigit(text[end + ending]) && ending <= MaxEnding)
            {
                ending++;
            }

            if (ending <= MaxEnding)
            {
                count++;
            }
        }

        return count;
    }

    private static void AppendFindings(StringBuilder text, List<Finding> findings, Book book)
    {
        foreach (var finding in findings)
        {
            text.Append("- ").Append(finding.Text);

            if (finding.Rule != null && book.LinkOf(finding.Rule) is { } link)
            {
                text.Append(" Rule: `").Append(finding.Rule).Append("`, ").Append(link);
            }

            text.Append('\n');
        }

        text.Append('\n');
    }

    /// <summary>The checks that bind the entry, under their groups, each with the id of the rule it tests; the ids of those rules.</summary>
    private static HashSet<string> AppendChecks(StringBuilder text, Declared entry, bool isNew, Book book)
    {
        var bound = book.Checks.Where(c => entry.IsBoundBy(c, isNew, book)).ToList();

        if (bound.Count == 0)
        {
            return [];
        }

        text.Append("## Checks (").Append(bound.Count).Append(")\n\n")
            .Append("Answer every one: pass, fail, open or not applicable, with the file and line that shows it. The rule a check tests is in brackets; read it with rule(id) before you call a fail a violation.\n\n");

        foreach (var group in bound.GroupBy(c => c.Group))
        {
            text.Append("### ").Append(group.Key).Append("\n\n");

            foreach (var check in group)
            {
                text.Append("- `").Append(check.Id).Append("`: ").Append(check.Text).Append(" (`").Append(check.Rule).Append("`)\n");
            }

            text.Append('\n');
        }

        return bound.Select(c => c.Rule).ToHashSet();
    }

    /// <summary>Every rule that binds the entry and that no check tests, by its id, as the sentence it opens with, under its page's link;
    /// the pages of reference by their ids.</summary>
    private static void AppendChecklist(StringBuilder text, Declared entry, HashSet<string> covered, Book book)
    {
        text.Append("## Rules\n\nrule(id) gives a rule's full text. Its link is its page's, with the #anchor of its id.")
            .Append(covered.Count > 0 ? " Listed below a page are the rules on it that no check above tests.\n\n" : "\n\n");

        var reference = new List<RulePage>();

        foreach (var page in book.Pages.Where(p => entry.IsBoundBy(p, book)))
        {
            if (page.Index)
            {
                reference.Add(page);
                continue;
            }

            text.Append("### ").Append(page.Title).Append(" (").Append(ScopeLabel(page.Scope)).Append("): ").Append(page.Url).Append('\n');

            // the text above a page's first heading introduces its rules and states none of its own
            var untested = page.Rules.Where(r => r.Anchor.Length > 0 && !covered.Contains(r.Id)).ToList();

            if (untested.Count > 0)
            {
                text.Append('\n');
            }

            foreach (var rule in untested)
            {
                text.Append("- `").Append(rule.Id).Append("`: ").Append(rule.Check ?? rule.Title).Append('\n');
            }

            text.Append('\n');
        }

        if (reference.Count > 0)
        {
            text.Append("Reference, for rule(id) where the review needs it: ")
                .Append(string.Join(", ", reference.SelectMany(p => p.Rules).Where(r => r.Anchor.Length > 0).Select(r => $"`{r.Id}`")))
                .Append(".\n\n");
        }
    }

    /// <summary>The entry's rule on each profile it runs, from the profile's box, and on the /spec route where its h1 or h2 suite runs against it.</summary>
    private static void AppendBoxes(StringBuilder text, Declared entry, Book book)
    {
        var key = entry.RuleKey(book);

        var profiles = entry.Tests.Select(t => book.Profiles.First(p => p.Id == t)).ToList();

        // h1 and h2 run their suites against /spec; h3 and ws need no route of the entry's
        if (entry.Spec.Any(s => s is "h1" or "h2"))
        {
            profiles.Add(book.Spec);
        }

        text.Append("## Its rule on each profile\n\n");

        if (profiles.Count == 0)
        {
            text.Append("It runs no profile.\n\n");
            return;
        }

        text.Append(key switch
        {
            "tuned" when book.Checks.Length > 0 => "A tuned entry's code is bound by each box's Standard line too, which the checks above test where the box does not repeat it: rule(\"<profile>#standard\") reads it. ",
            "tuned" => "A tuned entry's code is bound by each box's Standard line, its configuration by the Tuned line; one line alone is both. ",
            "infrastructure" => "Where a box has no infrastructure line, its engine line binds. ",
            _ => ""
        });

        text.Append("A box sits atop its profile's Implementation Guidelines: rule(\"<profile>#").Append(key ?? "standard").Append("\") gives its link, profile(<profile>) the contract.\n\n");

        // a line two profiles share (the gRPC pair, static-h2 and static-h3) is printed once, under both
        var lines = new List<(List<string> Ids, string Line)>();

        foreach (var profile in profiles)
        {
            var line = BoxLine(profile, entry, key, book);

            if (lines.FirstOrDefault(l => l.Line == line) is { Ids: { } ids })
            {
                ids.Add(profile.Id);
            }
            else
            {
                lines.Add(([profile.Id], line));
            }
        }

        foreach (var (ids, line) in lines)
        {
            text.Append("- ").Append(string.Join(", ", ids.Select(i => $"`{i}`"))).Append(line);
        }

        text.Append('\n');
    }

    /// <summary>What follows a profile's id in the checklist: why it does not count, where it does not, and the line of its box that binds the entry.</summary>
    private static string BoxLine(ProfileRules profile, Declared entry, string key, Book book)
    {
        var text = new StringBuilder();

        if (profile.Id == book.Spec.Id)
        {
            text.Append(" (the /spec route its compliance suites run against)");
        }
        else if (entry.ScoringNote(profile, book) is { } note)
        {
            text.Append(" (").Append(note).Append(')');
        }

        // a profile without an infrastructure rule binds infrastructure by its engine rule (infrastructure.md)
        var bound = key == "infrastructure" && !profile.Rules.ContainsKey(key) ? "engine" : key;

        if (bound == null || !profile.Rules.TryGetValue(bound, out var rule))
        {
            text.Append(": no line for ").Append(entry.Type ?? "this type").Append(" entries; the rules above apply.\n");
        }
        else if (bound == "tuned" && !book.Checks.Any(c => c.Profiles.Contains(profile.Id)) && profile.Rules.TryGetValue("standard", out var code) && code != rule)
        {
            // a tuned entry's implementation is Standard's; its tuned rule adds only configuration (tuned.md)
            text.Append(":\n  - Standard: ").Append(code).Append("\n  - Tuned: ").Append(rule).Append('\n');
        }
        else
        {
            text.Append(bound != key ? " (its engine line)" : "").Append(": ").Append(rule).Append('\n');
        }

        return text.ToString();
    }

    private static string WholePage(RulePage page, string note)
    {
        var text = new StringBuilder();

        text.Append("# ").Append(page.Title).Append(" (").Append(ScopeLabel(page.Scope)).Append("): ").Append(page.Url).Append("\n\n").Append(note);

        foreach (var rule in page.Rules)
        {
            // each heading with the id that cites it
            var end = rule.Markdown.IndexOf('\n');

            text.Append(rule.Anchor.Length == 0 ? rule.Markdown
                        : end < 0 ? $"{rule.Markdown} (`{rule.Id}`)"
                        : $"{rule.Markdown[..end]} (`{rule.Id}`){rule.Markdown[end..]}").Append("\n\n");
        }

        return text.ToString();
    }

    private static string Found(RulePage page, RuleSection rule)
        => $"From {page.Title} ({ScopeLabel(page.Scope)}): `{rule.Id}`, {rule.Url}\n\n{rule.Markdown}\n";

    /// <summary>A profile's box: the line of one type where the key names one, else every line.</summary>
    private static string Box(ProfileRules profile, string key, string note)
    {
        var text = new StringBuilder();

        text.Append("# ").Append(profile.Label).Append(" (`").Append(profile.Id).Append("`), its box: ").Append(profile.Url).Append("\n\n").Append(note);

        if (key != null)
        {
            text.Append("**").Append(Capitalize(key)).Append(":** ").Append(profile.Rules[key]).Append('\n');
        }
        else
        {
            AppendTypeRules(text, profile);
        }

        return text.ToString();
    }

    /// <summary>A section of a profile's page, with the sections below its heading.</summary>
    private static string Section(ProfileRules profile, string page, string anchor)
    {
        var sections = profile.Sections.Where(s => s.Page == page).ToList();
        var at = sections.FindIndex(s => s.Anchor == anchor);

        var text = new StringBuilder();

        text.Append("From ").Append(profile.Label).Append(" (`").Append(profile.Id).Append("`), ")
            .Append(page == "validation" ? "Validation" : "Implementation guidelines").Append(": ").Append(sections[at].Url).Append("\n\n");

        text.Append(sections[at].Markdown).Append('\n');

        for (var i = at + 1; i < sections.Count && sections[i].Level > sections[at].Level; i++)
        {
            text.Append('\n').Append(sections[i].Markdown).Append('\n');
        }

        return text.ToString();
    }

    /// <summary>Every heading outside fenced code made smaller by the given levels, to h6 at most.</summary>
    private static string Demote(string markdown, int levels)
    {
        var lines = markdown.Split('\n');
        var fenced = false;

        for (var i = 0; i < lines.Length; i++)
        {
            if (lines[i].StartsWith("```", StringComparison.Ordinal))
            {
                fenced = !fenced;
            }
            else if (!fenced && lines[i].StartsWith('#'))
            {
                var depth = lines[i].TakeWhile(c => c == '#').Count();

                if (depth < lines[i].Length && lines[i][depth] == ' ')
                {
                    lines[i] = new string('#', Math.Min(depth + levels, 6)) + lines[i][depth..];
                }
            }
        }

        return string.Join('\n', lines);
    }

    private static void AppendTypeRules(StringBuilder text, ProfileRules profile)
    {
        foreach (var key in new[] { "standard", "tuned", "engine", "infrastructure" })
        {
            if (profile.Rules.TryGetValue(key, out var rule))
            {
                text.Append("**").Append(Capitalize(key)).Append(":** ").Append(rule).Append("\n\n");
            }
        }

        if (profile.Rules.Count == 0)
        {
            text.Append("The profile states no rules by type: the rules of each type and mode apply as they are.\n\n");
        }
    }

    private static string Leagues(ProfileRules profile)
    {
        var leagues = new List<string>();

        if (profile.Scored.Framework) leagues.Add("frameworks");
        if (profile.Scored.Engine) leagues.Add("engines");
        if (profile.Scored.Infrastructure) leagues.Add("infrastructure");

        if (leagues.Count == 0)
        {
            return "none (reference only)";
        }

        return profile.New ? $"none yet: it is new, at weight 0, and then counts for {string.Join(", ", leagues)}" : string.Join(", ", leagues);
    }

    private static string ScopeLabel(string scope) => scope switch
    {
        "all" => "every entry",
        "framework" => "framework entries",
        "standard" => "framework entries; a tuned entry's code too",
        "tuned" => "framework entries in tuned mode",
        "engine" => "engine entries",
        "infrastructure" => "infrastructure entries",
        _ => scope
    };

    private static string Capitalize(string word) => word.Length == 0 ? word : char.ToUpperInvariant(word[0]) + word[1..];
}

/// <summary>What an entry's meta.json declares, read leniently: whatever is wrong with the file becomes a finding.</summary>
public sealed class Declared
{
    private static readonly string[] Expected = ["display_name", "language", "engine", "description", "repo", "enabled", "tests", "maintainers"];

    public string Name { get; private set; }

    /// <summary>The type the rules read: as declared, emerging where none is given, null where it is not a string.</summary>
    public string Type { get; private set; }

    public string Mode { get; private set; }

    public string Language { get; private set; }

    public string Engine { get; private set; }

    public bool Enabled { get; private set; } = true;

    public List<string> Tests { get; } = [];

    public List<string> Spec { get; } = [];

    /// <summary>The meta.json read: root as parsed, names its own properties as NamesIn found them.</summary>
    public static Declared Read(JsonData root, List<string> names, Book book, out List<Finding> problems, out List<Finding> checks)
    {
        var entry = new Declared();

        problems = [];
        checks = [];

        foreach (var name in names.Distinct().Where(n => !book.Meta.Keys.Contains(n)))
        {
            problems.Add(new($"`{name}` is not a field of meta.json.", "meta-json#fields"));
        }

        foreach (var twice in names.GroupBy(n => n).Where(g => g.Count() > 1))
        {
            problems.Add(new($"`{twice.Key}` appears {twice.Count()} times; the board reads the last, while a person reads the first.", "meta-json#fields"));
        }

        foreach (var key in Expected.Where(k => !root.TryGetProperty(k, out _)))
        {
            problems.Add(new($"`{key}` is missing.", "meta-json#fields"));
        }

        entry.Name = Text(root, "display_name", problems);
        entry.Language = Text(root, "language", problems);
        entry.Engine = Text(root, "engine", problems);
        entry.Mode = Text(root, "mode", problems);

        Text(root, "description", problems);
        Text(root, "repo", problems);

        if (!root.TryGetProperty("type", out _))
        {
            // the board ranks an entry without a type as emerging, so its rules are emerging's
            entry.Type = "emerging";
            problems.Add(new("`type` is not given, so the board reads it as emerging, and so do the rules below.", "implementation-rules#deciding-the-type"));
        }
        else
        {
            entry.Type = Text(root, "type", problems);

            if (entry.Type != null && !book.Meta.Types.Contains(entry.Type))
            {
                problems.Add(new($"`type` is \"{entry.Type}\", which is none of {string.Join(", ", book.Meta.Types)}: no league ranks it.", "implementation-rules#deciding-the-type"));
            }
        }

        var framework = entry.Type != null && book.Meta.FrameworkTypes.Contains(entry.Type);

        if (framework)
        {
            if (entry.Mode == null)
            {
                problems.Add(new("`mode` is missing: a framework entry declares \"standard\" or \"tuned\". The rules below read it as standard.", "frameworks#mode"));
            }
            else if (!book.Meta.Modes.Contains(entry.Mode))
            {
                problems.Add(new($"`mode` is \"{entry.Mode}\", which is neither \"standard\" nor \"tuned\". The rules below read it as standard.", "frameworks#mode"));
            }
        }
        else if (entry.Mode != null && entry.Type != null && book.Meta.Types.Contains(entry.Type))
        {
            problems.Add(new($"`mode` is for framework entries: {Article(entry.Type)} {entry.Type} entry leaves it out. Its type's rules apply whatever it says, but the board still reads it, and one marked tuned drops out of the standard rankings.", "meta-json#fields"));
        }

        if (root.TryGetProperty("enabled", out var enabled))
        {
            if (enabled.AsBoolean() == false)
            {
                entry.Enabled = false;
                checks.Add(new("`enabled` is false: the entry is not run, but results it already has stay on the board.", "meta-json#fields"));
            }
            else if (enabled.AsBoolean() != true)
            {
                problems.Add(new("`enabled` has to be true or false.", "meta-json#fields"));
            }
        }

        entry.Tests.AddRange(List(root, "tests", problems));

        foreach (var test in entry.Tests.GroupBy(t => t).Where(g => g.Count() > 1))
        {
            problems.Add(new($"`tests` lists \"{test.Key}\" more than once.", "meta-json#available-test-profiles"));
        }

        foreach (var test in entry.Tests.Distinct().Where(t => book.Profiles.All(p => p.Id != t)))
        {
            problems.Add(new($"`tests` lists \"{test}\", which is no profile. The profiles: {string.Join(", ", book.Profiles.Select(p => p.Id))}.", "meta-json#available-test-profiles"));
        }

        var tests = entry.Tests.Where(t => book.Profiles.Any(p => p.Id == t)).Distinct().ToList();

        entry.Tests.Clear();
        entry.Tests.AddRange(tests);

        entry.Spec.AddRange(List(root, "spec", problems));

        foreach (var suite in entry.Spec.Where(s => !book.Meta.Spec.Contains(s)))
        {
            problems.Add(new($"`spec` lists \"{suite}\", which is none of {string.Join(", ", book.Meta.Spec)}.", "meta-json#fields"));
        }

        var families = tests.Select(t => book.Profiles.First(p => p.Id == t)).GroupBy(p => p.Family).ToList();
        var onlyWsOrGrpc = families.Count > 0 && families.All(f => f.Key is "ws" or "grpc");

        var hasCompleteness = root.TryGetProperty("completeness", out var completeness);

        if (hasCompleteness)
        {
            if (entry.Type != null && book.Meta.Types.Contains(entry.Type) && !framework)
            {
                problems.Add(new($"`completeness` is graded for framework entries only; {Article(entry.Type)} {entry.Type} entry leaves it out.", "completeness#declaring-it"));
            }
            else if (!completeness.IsObject)
            {
                problems.Add(new("`completeness` has to be an object of axes, such as {\"middleware\": false}.", "completeness#declaring-it"));
            }
            else
            {
                foreach (var (axis, value) in completeness.Properties)
                {
                    if (!book.Meta.Axes.Contains(axis))
                    {
                        problems.Add(new($"`completeness` has \"{axis}\", which is none of {string.Join(", ", book.Meta.Axes)}.", "completeness#declaring-it"));
                    }
                    else if (value.Kind != JsonDataKind.Boolean)
                    {
                        problems.Add(new($"`completeness.{axis}` has to be true or false.", "completeness#declaring-it"));
                    }
                }

                if (onlyWsOrGrpc)
                {
                    problems.Add(new("`completeness` is given, but the entry runs only WebSocket or gRPC profiles, where the factor never applies: leave it out.", "completeness#declaring-it"));
                }
            }
        }
        else if (framework && families.Count > 0 && !onlyWsOrGrpc)
        {
            problems.Add(new("`completeness` is missing: a framework entry that runs any profile outside the WebSocket and gRPC boards declares it. Unassessed, it keeps its whole score.", "completeness#declaring-it"));
        }

        if (framework)
        {
            // a new framework entry runs every profile its league scores in each family it enters (frameworks/_index.md, Coverage)
            var partial = families.Select(f => (f.First().FamilyLabel, Missing: book.Profiles.Where(p => p.Family == f.Key && p.Scored.Framework && !p.New && !tests.Contains(p.Id)).Select(p => p.Id).ToList()))
                                  .Where(f => f.Missing.Count > 0)
                                  .Select(f => $"{f.FamilyLabel} without {string.Join(", ", f.Missing)}")
                                  .ToList();

            if (partial.Count > 0)
            {
                checks.Add(new($"Coverage: `tests` enters {string.Join("; ", partial)}. A new framework entry runs every scored profile of each family it enters, counted over every directory that shares its display_name, or it is an engine. One already on the board that covers less is accepted as it is for now.", "frameworks#coverage"));
            }

            if (hasCompleteness && completeness.IsObject)
            {
                var undone = new[] { "routing", "request", "response" }.Where(a => completeness[a]?.AsBoolean() == false).ToList();

                if (undone.Count > 0)
                {
                    checks.Add(new($"`completeness` says {string.Join(", ", undone)} is not done: check that the server does it at all. One that leaves routing, request parsing or response building to the application is an engine, not a framework.", "frameworks#http-work"));
                }
            }

            if (entry.Type is "flagship" or "emerging")
            {
                checks.Add(new($"The tier: the pull request gives public evidence of production use by people beyond the framework's authors. A new entry without it is experimental.", "frameworks#tiers"));
            }
        }

        if (Owner(root) is { } owner && root.TryGetProperty("maintainers", out var named) && named.IsArray &&
            named.Items.Any(m => string.Equals(m.AsString(), owner, StringComparison.OrdinalIgnoreCase)))
        {
            checks.Add(entry.IsBoundBy("standard", book)
                           ? new($"`maintainers` includes {owner}, who owns `repo`: the framework's own author submits it. Read the dependency manifest: a library by the framework's own authors counts only if it is well-established on its own.",
                                 "standard#use-standard-libraries-and-drivers")
                           : new($"`maintainers` includes {owner}, who owns `repo`: the server's own author submits it."));
        }

        if (root.TryGetProperty("maintainers", out var maintainers) && (!maintainers.IsArray || maintainers.Count == 0))
        {
            checks.Add(new("`maintainers` names nobody: a pull request that changes the entry notifies no one.", "meta-json#fields"));
        }

        return entry;
    }

    /// <summary>Its type, and for a framework its tier and mode, as the rules read them.</summary>
    public string Describe(Book book)
    {
        var what = Type switch
        {
            null => "no valid type",
            _ when book.Meta.FrameworkTypes.Contains(Type) => $"framework entry, {Type} tier, {(Mode is "tuned" ? "tuned" : "standard")} mode",
            _ => $"{Type} entry"
        };

        return what + (Enabled ? "" : ", disabled");
    }

    /// <summary>Whether a page binds the entry: by its scope, and where it names profiles, only an entry running one of them.</summary>
    public bool IsBoundBy(RulePage page, Book book)
        => IsBoundBy(page.Scope, book) && (page.Profiles is not { Length: > 0 } || page.Profiles.Any(Tests.Contains));

    /// <summary>Whether the rules of a scope bind the entry. A framework without a valid mode is read as standard; the
    /// Standard rules bind a tuned entry too, but for the few its own page relaxes.</summary>
    public bool IsBoundBy(string scope, Book book)
    {
        var framework = Type != null && book.Meta.FrameworkTypes.Contains(Type);

        return scope switch
        {
            "all" => true,
            "framework" => framework,
            "standard" => framework,
            "tuned" => framework && Mode == "tuned",
            "engine" => Type == "engine",
            "infrastructure" => Type == "infrastructure",
            _ => false
        };
    }

    /// <summary>Whether a check binds the entry. Unlike a page's, its "standard" leaves tuned entries out: what binds both modes says framework.</summary>
    public bool IsBoundBy(ReviewCheck check, bool isNew, Book book)
        => IsBoundBy(check.Scope, book) && (check.Scope != "standard" || Mode != "tuned")
           && (!check.New || isNew)
           && (check.Profiles is not { Length: > 0 } || check.Profiles.Any(Tests.Contains));

    /// <summary>Which rule of a profile's box binds the entry: its mode for a framework, else its type.</summary>
    public string RuleKey(Book book)
    {
        if (Type != null && book.Meta.FrameworkTypes.Contains(Type))
        {
            return Mode == "tuned" ? "tuned" : "standard";
        }

        return Type is "engine" or "infrastructure" ? Type : null;
    }

    /// <summary>Why a profile the entry runs does not count in its composite, null where it does.</summary>
    public string ScoringNote(ProfileRules profile, Book book)
    {
        var counted = Type switch
        {
            null => false,
            _ when book.Meta.FrameworkTypes.Contains(Type) => profile.Scored.Framework,
            "engine" => profile.Scored.Engine,
            "infrastructure" => profile.Scored.Infrastructure,
            _ => false
        };

        if (!counted)
        {
            return "not counted: reference only for its league";
        }

        return profile.New ? "not counted yet: new, at weight 0" : null;
    }

    /// <summary>The owner of a github.com `repo`, null for anything else.</summary>
    private static string Owner(JsonData root)
    {
        if (root["repo"]?.AsString() is not { } url)
        {
            return null;
        }

        var at = url.IndexOf("github.com/", StringComparison.OrdinalIgnoreCase);

        if (at < 0)
        {
            return null;
        }

        var rest = url[(at + "github.com/".Length)..];
        var slash = rest.IndexOf('/');

        return slash > 0 ? rest[..slash] : null;
    }

    private static string Article(string word) => word.Length > 0 && "aeiou".Contains(char.ToLowerInvariant(word[0])) ? "an" : "a";

    private static string Text(JsonData root, string key, List<Finding> problems)
    {
        if (!root.TryGetProperty(key, out var value))
        {
            return null;
        }

        if (string.IsNullOrWhiteSpace(value.AsString()))
        {
            problems.Add(new($"`{key}` has to be a string that is not empty.", "meta-json#fields"));
            return null;
        }

        return value.AsString();
    }

    private static List<string> List(JsonData root, string key, List<Finding> problems)
    {
        var list = new List<string>();

        if (!root.TryGetProperty(key, out var value))
        {
            return list;
        }

        if (!value.IsArray)
        {
            problems.Add(new($"`{key}` has to be a list of strings.", "meta-json#fields"));
            return list;
        }

        foreach (var item in value.Items)
        {
            if (!string.IsNullOrWhiteSpace(item.AsString()))
            {
                list.Add(item.AsString());
            }
            else
            {
                problems.Add(new($"`{key}` holds {KindOf(item)} where a name belongs.", "meta-json#fields"));
            }
        }

        return list;
    }

    /// <summary>What a value is, in JSON's words: true and false rather than boolean.</summary>
    private static string KindOf(JsonData value)
        => value.Kind == JsonDataKind.Boolean ? (value.AsBoolean() == true ? "true" : "false") : value.Kind.ToString().ToLowerInvariant();

    /// <summary>
    /// The names of a JSON object's own properties as they are written, in order and every time each appears.
    /// JsonData keeps a name once, with the last of its values, so a name given twice is seen only here. The text
    /// has parsed already: the walk reads it as valid JSON, a string at a time.
    /// </summary>
    public static List<string> NamesIn(string json)
    {
        var names = new List<string>();
        var depth = 0;

        for (var i = 0; i < json.Length; i++)
        {
            switch (json[i])
            {
                case '"':
                    var start = i;

                    // to the closing quote, past every escaped character
                    for (i++; i < json.Length && json[i] != '"'; i++)
                    {
                        if (json[i] == '\\')
                        {
                            i++;
                        }
                    }

                    // a string in the object itself that a colon follows is one of its names
                    if (depth == 1 && NextAfterSpace(json, i + 1) == ':')
                    {
                        names.Add(Serializer.Json.Parse(json[start..(i + 1)]).AsString());
                    }

                    break;

                case '{' or '[':
                    depth++;
                    break;

                case '}' or ']':
                    depth--;
                    break;
            }
        }

        return names;
    }

    private static char NextAfterSpace(string json, int from)
    {
        while (from < json.Length && json[from] is ' ' or '\t' or '\n' or '\r')
        {
            from++;
        }

        return from < json.Length ? json[from] : '\0';
    }
}
