// The records: every publish, the entries and results as of the newest one, each result as
// every publish left it, which content each path of the site is (Site.cs), and the visitors'
// votes on the entries' tiers (TierVotes.cs), which no publish touches. The tables are
// the migrations' in resources/migrations/; ArenaContext only maps them.
//
// A publish is a whole snapshot of the HttpArena repository's site/data at one commit of main,
// and it replaces what was there: a row the snapshot no longer has is removed, and its history
// gets a NULL row for that publish. Rows are kept as the JSON benchmark.sh wrote them, compacted,
// and compared by a hash of that JSON, so publishing the same data twice changes nothing.
//
// Every call makes a context on a connection of its own and uses it synchronously.

using System.Security.Cryptography;

/// <summary>What the HttpArena repository sends: site/data as of one commit of main.</summary>
/// <param name="Host">site/data/current.json: the benchmark machine</param>
/// <param name="Frameworks">site/data/frameworks.json: every entry, by display name</param>
/// <param name="Results">site/data/results/*.json, by file name without .json (the slug)</param>
public record Snapshot(string Commit, int? Pr, string Title, JsonData Host,
                       Dictionary<string, JsonData> Frameworks, Dictionary<string, ResultsFile> Results);

/// <summary>One file of site/data/results/: an entry's rows by "{profile}-{conns}".</summary>
public record ResultsFile(string Framework, Dictionary<string, JsonData> Results);

/// <summary>What a publish did. Unchanged: it was the newest publish's commit again, with the same data.</summary>
public record PublishSummary(long Id, string Commit, int Frameworks, int Rows, int Changed, int Removed, bool Unchanged);

public record PublishInfo(long Id, DateTime Created, string Commit, int? Pr, string Title, int Changed, int Removed);

public sealed class PublishEntry
{
    public long Id { get; set; }

    public DateTime Created { get; set; }

    public string Commit { get; set; }

    public int? Pr { get; set; }

    public string Title { get; set; } = "";

    public string Host { get; set; } = "{}";

    public int Changed { get; set; }

    public int Removed { get; set; }
}

public sealed class FrameworkEntry
{
    public string Name { get; set; }

    public string Meta { get; set; }

    public long PublishId { get; set; }
}

public sealed class ResultEntry
{
    public string Framework { get; set; }

    public string Key { get; set; }

    public string Slug { get; set; }

    public string Row { get; set; }

    public string Hash { get; set; }

    public long PublishId { get; set; }
}

public sealed class HistoryEntry
{
    public long Id { get; set; }

    public string Slug { get; set; }

    public string Framework { get; set; }

    public string Key { get; set; }

    /// <summary>The row as this publish left it - null where it removed it.</summary>
    public string Row { get; set; }

    public long PublishId { get; set; }
}

public sealed class SitePublishEntry
{
    public long Id { get; set; }

    public DateTime Created { get; set; }

    public string Commit { get; set; }

    public int Files { get; set; }

    public int Changed { get; set; }

    public int Removed { get; set; }
}

public sealed class SiteFileEntry
{
    public string Path { get; set; }

    public string Sha256 { get; set; }
}

public sealed class ArenaContext(SqliteConnection connection) : DbContext
{
    public DbSet<PublishEntry> Publishes => Set<PublishEntry>();

    public DbSet<FrameworkEntry> Frameworks => Set<FrameworkEntry>();

    public DbSet<ResultEntry> Results => Set<ResultEntry>();

    public DbSet<HistoryEntry> History => Set<HistoryEntry>();

    public DbSet<SitePublishEntry> SitePublishes => Set<SitePublishEntry>();

    public DbSet<SiteFileEntry> SiteFiles => Set<SiteFileEntry>();

    public DbSet<TierVoteEntry> TierVotes => Set<TierVoteEntry>();

    protected override void OnConfiguring(DbContextOptionsBuilder options)
        => options.UseSqlite(connection, contextOwnsConnection: true);

    protected override void OnModelCreating(ModelBuilder model)
    {
        var publish = model.Entity<PublishEntry>().ToTable("publishes");
        publish.Property(p => p.Commit).HasColumnName("commit_sha");
        publish.Property(p => p.Created).HasConversion(t => Times.Write(t), t => Times.Read(t));

        var framework = model.Entity<FrameworkEntry>().ToTable("frameworks");
        framework.HasKey(f => f.Name);
        framework.Property(f => f.PublishId).HasColumnName("publish_id");

        var result = model.Entity<ResultEntry>().ToTable("results");
        result.HasKey(r => new { r.Framework, r.Key });
        result.Property(r => r.Key).HasColumnName("result_key");
        result.Property(r => r.Row).HasColumnName("row_json");
        result.Property(r => r.PublishId).HasColumnName("publish_id");

        var history = model.Entity<HistoryEntry>().ToTable("result_history");
        history.Property(h => h.Key).HasColumnName("result_key");
        history.Property(h => h.Row).HasColumnName("row_json");
        history.Property(h => h.PublishId).HasColumnName("publish_id");

        var sitePublish = model.Entity<SitePublishEntry>().ToTable("site_publishes");
        sitePublish.Property(p => p.Commit).HasColumnName("commit_sha");
        sitePublish.Property(p => p.Created).HasConversion(t => Times.Write(t), t => Times.Read(t));

        var siteFile = model.Entity<SiteFileEntry>().ToTable("site_files");
        siteFile.HasKey(f => f.Path);

        var vote = model.Entity<TierVoteEntry>().ToTable("tier_votes");
        vote.HasKey(v => new { v.Framework, v.VoterHash });
        vote.Property(v => v.VoterHash).HasColumnName("voter_hash");
        vote.Property(v => v.CastAt).HasColumnName("cast_at").HasConversion(t => Times.Write(t), t => Times.Read(t));
        vote.Property(v => v.ChangedAt).HasColumnName("changed_at").HasConversion(t => Times.Write(t), t => Times.Read(t));
    }
}

/// <summary>Times as ISO 8601 text in UTC, which sorts as it should and reads well.</summary>
public static class Times
{
    public static string Write(DateTime value) => value.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture);

    public static DateTime Read(string value) => DateTime.Parse(value, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind);
}

public sealed class ArenaStore
{
    private const int MaxTitle = 300;

    /// <summary>
    /// The snapshot a request carries, read by the platform's serializer into the records above: each entry's
    /// meta.json, each row and the host become a JsonData of their own, so the platform's cap on the nodes of one
    /// parse applies to each of them, never to the whole snapshot.
    /// </summary>
    public static async ValueTask<Snapshot> ReadAsync(Stream body)
    {
        try
        {
            return await Serializer.Json.DeserializeAsync<Snapshot>(body);
        }
        catch (Exception e)
        {
            throw new ProviderException(ResponseStatus.BadRequest, $"The snapshot could not be read: {e.Message}");
        }
    }

    public PublishSummary Publish(Snapshot snapshot)
    {
        Validate(snapshot);

        using var db = new ArenaContext(Database.GetConnection());

        // all of it or none: a failed publish leaves the previous one standing
        using var transaction = db.Database.BeginTransaction();

        var last = db.Publishes.AsNoTracking().OrderByDescending(p => p.Id).FirstOrDefault();

        var publish = new PublishEntry
        {
            Created = DateTime.UtcNow,
            Commit = snapshot.Commit,
            Pr = snapshot.Pr,
            Title = Clip(snapshot.Title ?? "", MaxTitle),
            Host = snapshot.Host is { IsObject: true } host ? Json.Compact(host) : "{}"
        };

        db.Publishes.Add(publish);
        db.SaveChanges();

        var frameworksChanged = PublishFrameworks(db, snapshot, publish.Id);

        var (rows, changed, removed) = PublishResults(db, snapshot, publish.Id);

        if (changed == 0 && removed == 0 && !frameworksChanged && last != null && last.Commit == publish.Commit && last.Host == publish.Host)
        {
            // the same commit with the same data again - a workflow that ran twice
            transaction.Rollback();

            return new PublishSummary(last.Id, last.Commit, snapshot.Frameworks.Count, rows, 0, 0, Unchanged: true);
        }

        publish.Changed = changed;
        publish.Removed = removed;

        db.SaveChanges();
        transaction.Commit();

        return new PublishSummary(publish.Id, publish.Commit, snapshot.Frameworks.Count, rows, changed, removed, Unchanged: false);
    }

    /// <summary>site/data/frameworks.json, as the newest publish had it.</summary>
    public string FrameworksJson()
    {
        using var db = new ArenaContext(Database.GetConnection());

        var frameworks = db.Frameworks.AsNoTracking().OrderBy(f => f.Name).Select(f => new { f.Name, f.Meta }).ToList();

        var json = new JsonText().StartObject();

        foreach (var framework in frameworks)
        {
            json.Name(framework.Name).Raw(framework.Meta);
        }

        return json.EndObject().ToString();
    }

    /// <summary>Every file of site/data/results/, by slug - or the one file of that slug, null where there is none.</summary>
    public string ResultsJson(string slug = null)
    {
        using var db = new ArenaContext(Database.GetConnection());

        var query = db.Results.AsNoTracking();

        if (slug != null)
        {
            query = query.Where(r => r.Slug == slug);
        }

        var rows = query.OrderBy(r => r.Slug).ThenBy(r => r.Key).Select(r => new { r.Slug, r.Framework, r.Key, r.Row }).ToList();

        if (slug != null && rows.Count == 0)
        {
            return null;
        }

        var json = new JsonText();

        if (slug == null)
        {
            json.StartObject();
        }

        foreach (var file in rows.GroupBy(r => r.Slug))
        {
            if (slug == null)
            {
                json.Name(file.Key);
            }

            // the shape rebuild_site_data.py writes: {framework, results: {key: row}}
            json.StartObject()
                .Name("framework").String(file.First().Framework)
                .Name("results").StartObject();

            foreach (var row in file)
            {
                json.Name(row.Key).Raw(row.Row);
            }

            json.EndObject().EndObject();
        }

        if (slug == null)
        {
            json.EndObject();
        }

        return json.ToString();
    }

    /// <summary>site/data/current.json as of the newest publish, null before the first.</summary>
    public string HostJson()
    {
        using var db = new ArenaContext(Database.GetConnection());

        return db.Publishes.AsNoTracking().OrderByDescending(p => p.Id).Select(p => p.Host).FirstOrDefault();
    }

    public List<PublishInfo> Publishes(int limit)
    {
        using var db = new ArenaContext(Database.GetConnection());

        return db.Publishes.AsNoTracking()
                           .OrderByDescending(p => p.Id)
                           .Take(Math.Clamp(limit, 1, 200))
                           .Select(p => new PublishInfo(p.Id, p.Created, p.Commit, p.Pr, p.Title, p.Changed, p.Removed))
                           .ToList();
    }

    /// <summary>One row through every publish that changed it, oldest first.</summary>
    public string HistoryJson(string slug, string key)
    {
        using var db = new ArenaContext(Database.GetConnection());

        var changes = (from h in db.History.AsNoTracking()
                       where h.Slug == slug && h.Key == key
                       join p in db.Publishes.AsNoTracking() on h.PublishId equals p.Id
                       orderby h.PublishId
                       select new { p.Id, p.Created, p.Commit, p.Pr, h.Row }).ToList();

        var json = new JsonText().StartArray();

        foreach (var change in changes)
        {
            json.StartObject()
                .Name("publish").Number(change.Id)
                .Name("created").String(Times.Write(change.Created))
                .Name("commit").String(change.Commit)
                .Name("pr").Raw(change.Pr is { } pr ? pr.ToString(CultureInfo.InvariantCulture) : "null")
                .Name("row").Raw(change.Row ?? "null")
                .EndObject();
        }

        return json.EndArray().ToString();
    }

    private static bool PublishFrameworks(ArenaContext db, Snapshot snapshot, long publishId)
    {
        var changed = false;

        var known = db.Frameworks.ToDictionary(f => f.Name);

        foreach (var (name, meta) in snapshot.Frameworks)
        {
            var json = Json.Compact(meta);

            if (known.Remove(name, out var entry))
            {
                if (entry.Meta != json)
                {
                    entry.Meta = json;
                    entry.PublishId = publishId;
                    changed = true;
                }
            }
            else
            {
                db.Frameworks.Add(new FrameworkEntry { Name = name, Meta = json, PublishId = publishId });
                changed = true;
            }
        }

        // what is left is no longer in frameworks.json
        if (known.Count > 0)
        {
            db.Frameworks.RemoveRange(known.Values);
            changed = true;
        }

        return changed;
    }

    private static (int Rows, int Changed, int Removed) PublishResults(ArenaContext db, Snapshot snapshot, long publishId)
    {
        int rows = 0, changed = 0, removed = 0;

        var current = db.Results.ToDictionary(r => (r.Framework, r.Key));

        var seen = new HashSet<(string, string)>();

        foreach (var (slug, file) in snapshot.Results)
        {
            foreach (var (key, value) in file.Results)
            {
                if (!seen.Add((file.Framework, key)))
                {
                    throw new ProviderException(ResponseStatus.BadRequest, $"{file.Framework} has more than one {key} row: two files name the same framework.");
                }

                rows++;

                var row = Json.Compact(value);

                var hash = Json.Hash(row);

                if (current.Remove((file.Framework, key), out var entry))
                {
                    if (entry.Hash == hash && entry.Slug == slug)
                    {
                        continue;
                    }

                    entry.Slug = slug;
                    entry.Row = row;
                    entry.Hash = hash;
                    entry.PublishId = publishId;
                }
                else
                {
                    db.Results.Add(new ResultEntry { Framework = file.Framework, Key = key, Slug = slug, Row = row, Hash = hash, PublishId = publishId });
                }

                db.History.Add(new HistoryEntry { Slug = slug, Framework = file.Framework, Key = key, Row = row, PublishId = publishId });

                changed++;
            }
        }

        // what is left was in the previous publish and is not in this one
        foreach (var gone in current.Values)
        {
            db.Results.Remove(gone);
            db.History.Add(new HistoryEntry { Slug = gone.Slug, Framework = gone.Framework, Key = gone.Key, Row = null, PublishId = publishId });

            removed++;
        }

        return (rows, changed, removed);
    }

    private static void Validate(Snapshot snapshot)
    {
        if (snapshot == null)
        {
            throw new ProviderException(ResponseStatus.BadRequest, "Send the snapshot as JSON: {commit, pr, title, host, frameworks, results}.");
        }

        if (snapshot.Commit is not { Length: >= 7 and <= 40 } commit || !commit.All(Uri.IsHexDigit))
        {
            throw new ProviderException(ResponseStatus.BadRequest, "commit is the hex SHA of the commit the snapshot was taken at.");
        }

        if (snapshot.Frameworks is not { Count: > 0 })
        {
            throw new ProviderException(ResponseStatus.BadRequest, "frameworks is site/data/frameworks.json, and it has entries.");
        }

        if (snapshot.Results == null)
        {
            throw new ProviderException(ResponseStatus.BadRequest, "results is site/data/results/*.json, by slug.");
        }

        foreach (var (slug, file) in snapshot.Results)
        {
            if (!Names.IsSlug(slug))
            {
                throw new ProviderException(ResponseStatus.BadRequest, $"{slug} is not a slug, which is lower case letters, digits, dots, underscores and dashes.");
            }

            if (file?.Framework is not { Length: > 0 and <= 200 } || file.Results == null)
            {
                throw new ProviderException(ResponseStatus.BadRequest, $"results/{slug} needs its framework and its results.");
            }

            foreach (var (key, row) in file.Results)
            {
                if (!Names.IsResultKey(key))
                {
                    throw new ProviderException(ResponseStatus.BadRequest, $"results/{slug} has the key {key}, which is not {{profile}}-{{conns}}.");
                }

                if (row is not { IsObject: true })
                {
                    throw new ProviderException(ResponseStatus.BadRequest, $"results/{slug}/{key} is not an object.");
                }
            }
        }
    }

    private static string Clip(string value, int max) => value.Length <= max ? value : value[..max];
}

/// <summary>JSON as text: the stored form of a value, and a hash of it.</summary>
public static class Json
{
    /// <summary>
    /// The value as compact JSON, in the order its properties came in: numbers as they were written, strings escaped
    /// as JsonData writes them (non-ASCII and HTML-sensitive characters as \uXXXX). A missing value is null.
    /// </summary>
    public static string Compact(JsonData value) => value?.RawJson ?? "null";

    /// <summary>The text as a JSON string, escaped as Compact escapes strings.</summary>
    public static string Quote(string value) => JsonData.FromString(value).RawJson;

    public static string Hash(string json) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(json))).ToLowerInvariant();
}

/// <summary>
/// Writing JSON as text, without going through objects: stored rows go in as they are. Compact, with names and
/// strings escaped as Compact escapes them; it checks nothing, so its callers write whole objects and arrays.
/// </summary>
public sealed class JsonText
{
    private readonly StringBuilder _json = new();

    // whether a value was written at this level, so the next one is separated from it
    private bool _separate;

    public JsonText StartObject() => Open('{');

    public JsonText EndObject() => Close('}');

    public JsonText StartArray() => Open('[');

    public JsonText EndArray() => Close(']');

    public JsonText Name(string name)
    {
        Separate();
        _json.Append(Json.Quote(name)).Append(':');
        _separate = false;
        return this;
    }

    /// <summary>A value that is JSON already, such as a stored row.</summary>
    public JsonText Raw(string json)
    {
        Separate();
        _json.Append(json);
        _separate = true;
        return this;
    }

    public JsonText String(string value) => Raw(Json.Quote(value));

    public JsonText Number(long value) => Raw(value.ToString(CultureInfo.InvariantCulture));

    public override string ToString() => _json.ToString();

    private JsonText Open(char bracket)
    {
        Separate();
        _json.Append(bracket);
        _separate = false;
        return this;
    }

    private JsonText Close(char bracket)
    {
        _json.Append(bracket);
        _separate = true;
        return this;
    }

    private void Separate()
    {
        if (_separate)
        {
            _json.Append(',');
        }
    }
}

/// <summary>What a slug, a result key, the parts of a log's path, a path of the site and a SHA-256 may be.</summary>
public static class Names
{
    /// <summary>As rebuild_site_data.py's _slug makes them: [a-z0-9._-], not starting with a dot.</summary>
    public static bool IsSlug(string value)
        => value is { Length: > 0 and <= 100 } && value[0] != '.' && value.All(c => c is >= 'a' and <= 'z' or >= '0' and <= '9' or '.' or '_' or '-');

    /// <summary>"{profile}-{conns}": baseline-4096, latency-500k-8cpu-1024.</summary>
    public static bool IsResultKey(string value)
    {
        if (value is not { Length: >= 3 and <= 100 })
        {
            return false;
        }

        var dash = value.LastIndexOf('-');

        return dash > 0 && IsProfile(value[..dash]) && IsConnections(value[(dash + 1)..]);
    }

    public static bool IsProfile(string value)
        => value is { Length: > 0 and <= 64 } && value[0] != '-' && value.All(c => c is >= 'a' and <= 'z' or >= '0' and <= '9' or '-');

    public static bool IsConnections(string value)
        => value is { Length: > 0 and <= 7 } && value.All(char.IsAsciiDigit);

    /// <summary>The log of one entry: what benchmark.sh names it, {framework dir}.log.</summary>
    public static bool IsLogName(string value)
        => value is { Length: > 4 and <= 128 } && value.EndsWith(".log", StringComparison.Ordinal) && char.IsAsciiLetterOrDigit(value[0])
           && !value.Contains("..") && value.All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '_' or '-');

    /// <summary>A file of the site: docs/scoring/index.html - folders and a name of [A-Za-z0-9._-], none starting with a dot.</summary>
    public static bool IsSitePath(string value)
        => value is { Length: > 0 and <= 300 }
           && value.Split('/').All(part => part is { Length: > 0 and <= 128 } && part[0] != '.' && part.All(c => char.IsAsciiLetterOrDigit(c) || c is '.' or '_' or '-'));

    /// <summary>A SHA-256 as 64 lower case hex digits, which is how content is named.</summary>
    public static bool IsSha256(string value)
        => value is { Length: 64 } && value.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');
}
