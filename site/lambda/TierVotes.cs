// api/votes: which tier visitors think each framework entry belongs in - flagship, emerging or
// experimental, its meta.json type - voted on the site's /tiers/ page. Anonymous: nobody signs
// in, and nothing about a visitor is kept. A browser makes a random token, keeps it in
// localStorage and sends it with each vote; the database keeps the SHA-256 of the entry's name
// and that token, never the token, so a browser has one vote per entry that it can change or
// take back, and its votes on two entries cannot be told to be one browser's. Limits.cs counts a
// network's votes in memory, and only there.
//
// A vote names the tier the entry belongs in, its current one included: a vote for the tier it
// is in says that tier is right. The votes are for the maintainers to read when they review an
// entry's tier, which its meta.json sets; they move nothing themselves.
//
//   GET   api/votes    every entry's votes: { "actix": { "flagship": 3, "emerging": 1, "experimental": 0 } }
//   POST  api/votes    { voter, framework, tier }: this browser's vote on one entry, tier null to take it
//                      back; answers { framework, tier, votes } - the tier this browser has there now

using System.Security.Cryptography;

/// <summary>A vote: this browser's tier for one entry, or none to take its vote back.</summary>
/// <param name="Voter">The browser's random token: 16 to 64 letters, digits, dashes or underscores</param>
/// <param name="Framework">The entry's name, as api/frameworks has it</param>
/// <param name="Tier">flagship, emerging or experimental; null takes the vote back</param>
public sealed record VoteInput(string Voter, string Framework, string Tier);

/// <summary>How many votes say each tier, for one entry.</summary>
public sealed record TierCounts(int Flagship, int Emerging, int Experimental);

/// <summary>What a vote answers: the entry's votes, and the tier this browser has there now (null: none).</summary>
public sealed record VoteAnswer(string Framework, string Tier, TierCounts Votes);

public sealed class TierVoteEntry
{
    public string Framework { get; set; }

    public string VoterHash { get; set; }

    public string Tier { get; set; }

    public DateTime CastAt { get; set; }

    public DateTime ChangedAt { get; set; }
}

public sealed class TierVotes(Limits limits)
{
    /// <summary>The tiers of a framework entry, as meta.json names them.</summary>
    public static readonly string[] Tiers = ["flagship", "emerging", "experimental"];

    public IHandlerBuilder Routes() => Inline.Create()
                                             .Get(() => CountsAsync())
                                             .Post((IRequest request, VoteInput vote) => VoteAsync(request, vote));

    public async Task<Dictionary<string, TierCounts>> CountsAsync()
    {
        await using var db = new ArenaContext(await Database.GetConnectionAsync());

        var rows = await db.TierVotes.GroupBy(v => new { v.Framework, v.Tier })
                                     .Select(g => new { g.Key.Framework, g.Key.Tier, Votes = g.Count() })
                                     .ToListAsync();

        return rows.GroupBy(r => r.Framework, StringComparer.Ordinal)
                   .ToDictionary(g => g.Key, g => Count(g.Select(r => (r.Tier, r.Votes))), StringComparer.Ordinal);
    }

    public async Task<VoteAnswer> VoteAsync(IRequest request, VoteInput vote)
    {
        if (vote == null || !IsVoterToken(vote.Voter))
        {
            throw new ProviderException(ResponseStatus.BadRequest, "Your browser sent no voter token. Reload the page and vote again.");
        }

        if (vote.Tier != null && !Tiers.Contains(vote.Tier))
        {
            throw new ProviderException(ResponseStatus.BadRequest, "A tier is flagship, emerging or experimental.");
        }

        if (vote.Framework is not { Length: > 0 and <= 100 })
        {
            throw NoEntry();
        }

        var network = Networks.Of(request);

        Throttle("vote", network, 300, TimeSpan.FromMinutes(10), "That is a lot of votes from your network in a short time. Please wait a few minutes and vote again.");

        var now = DateTime.UtcNow;

        // per entry, so that a browser's votes on two entries cannot be matched up
        var voter = Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(vote.Framework + "\n" + vote.Voter)));

        await using var db = new ArenaContext(await Database.GetConnectionAsync());

        // the transaction takes the database's writer first, so two votes of one browser at once
        // cannot both find no vote and both add one
        await using (var transaction = await db.Database.BeginTransactionAsync())
        {
            if (!await IsVotableAsync(db, vote.Framework))
            {
                throw NoEntry();
            }

            Throttle("vote:" + vote.Framework, network, 10, TimeSpan.FromDays(1), "That is a lot of votes on this entry from your network today. Please vote on it again tomorrow.");

            var ballot = await db.TierVotes.FindAsync(vote.Framework, voter);

            if (vote.Tier == null)
            {
                if (ballot != null)
                {
                    db.TierVotes.Remove(ballot);
                }
            }
            else if (ballot == null)
            {
                db.TierVotes.Add(new TierVoteEntry { Framework = vote.Framework, VoterHash = voter, Tier = vote.Tier, CastAt = now, ChangedAt = now });
            }
            else if (ballot.Tier != vote.Tier)
            {
                ballot.Tier = vote.Tier;
                ballot.ChangedAt = now;
            }

            await db.SaveChangesAsync();

            await transaction.CommitAsync();
        }

        var counts = await db.TierVotes.Where(v => v.Framework == vote.Framework)
                                       .GroupBy(v => v.Tier)
                                       .Select(g => new { Tier = g.Key, Votes = g.Count() })
                                       .ToListAsync();

        return new VoteAnswer(vote.Framework, vote.Tier, Count(counts.Select(c => (c.Tier, c.Votes))));
    }

    /// <summary>Whether the newest publish has an entry of this name in one of the three tiers.</summary>
    private static async Task<bool> IsVotableAsync(ArenaContext db, string framework)
    {
        var meta = await db.Frameworks.Where(f => f.Name == framework).Select(f => f.Meta).FirstOrDefaultAsync();

        if (meta == null)
        {
            return false;
        }

        // an entry without a type is emerging, as on the board
        var tier = Serializer.Json.Parse(meta)["type"]?.AsString() ?? "emerging";

        return Tiers.Contains(tier);
    }

    private static TierCounts Count(IEnumerable<(string Tier, int Votes)> rows)
    {
        int flagship = 0, emerging = 0, experimental = 0;

        foreach (var (tier, votes) in rows)
        {
            switch (tier)
            {
                case "flagship": flagship += votes; break;
                case "emerging": emerging += votes; break;
                case "experimental": experimental += votes; break;
            }
        }

        return new TierCounts(flagship, emerging, experimental);
    }

    /// <summary>A voter token is made by the browser: 16 to 64 letters, digits, dashes or underscores.</summary>
    private static bool IsVoterToken(string token)
        => token is { Length: >= 16 and <= 64 } && token.All(c => char.IsAsciiLetterOrDigit(c) || c is '-' or '_');

    private void Throttle(string action, string network, int max, TimeSpan per, string message)
    {
        if (!limits.Allow(action, network, max, per))
        {
            throw new ProviderException(ResponseStatus.TooManyRequests, message);
        }
    }

    private static ProviderException NoEntry() => new(ResponseStatus.NotFound, "There is no flagship, emerging or experimental entry of that name.");
}
