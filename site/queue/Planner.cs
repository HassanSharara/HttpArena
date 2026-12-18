// The order of the queue, and when each job is expected to start and end.
//
// A job's place is the time it was asked for, moved:
//   - earlier by CreditHours when every entry it runs is flagship or emerging;
//   - for a benchmark request (not a compliance or resilience one, and not from a whitelisted
//     requester): later by PenaltyPerHour for every hour of the bench host its requester's
//     benchmark runs used lately - a run's hours halve every HalfLifeHours, and nothing older
//     than WindowDays counts - and for the hours of their own benchmarks already placed ahead of
//     it in this queue. So the more somebody asks, the longer their next run waits;
//   - by whatever a maintainer moved it (OffsetHours), and without the fair-share part when a
//     maintainer waived it.
// A job a maintainer pinned to the front goes first, the earliest pin first.
//
// The queue is placed one job at a time: the job with the earliest effective time goes next,
// its estimate moves the clock on, and its requester's hours grow by it - so of two benchmark
// requests by one person, the second goes behind somebody else's request between them. Nobody
// waits forever: a job's effective time never moves later once its requester stops asking, and
// every new request is placed at its own time or after it, less the credit.

public static class Planner
{
    public const double CreditHours = 4;

    public static readonly string[] CreditTypes = ["flagship", "emerging"];

    public const double HalfLifeHours = 48;

    public const int WindowDays = 7;

    public const double PenaltyPerHour = 1.0;

    /// <summary>Requests that are never charged or delayed for fair share.</summary>
    public static readonly string[] FreeCommands = ["spec", "resilience"];

    public static Rules Describe(ISet<string> whitelist)
        => new(CreditHours, CreditTypes, HalfLifeHours, WindowDays, PenaltyPerHour, FreeCommands, [.. whitelist.Order(StringComparer.OrdinalIgnoreCase)]);

    /// <summary>Whether fair share applies: a benchmark request by somebody not on the whitelist.</summary>
    public static bool Charged(Job job, ISet<string> whitelist)
        => !FreeCommands.Contains(job.Command) && !whitelist.Contains(job.Requester);

    /// <summary>The credit is for jobs that run nothing but flagship and emerging entries.</summary>
    public static bool Credited(List<Unit> units) => units.Count > 0 && units.All(u => CreditTypes.Contains(u.Type));

    public sealed record Usage(double Hours, double Decayed, int Runs);

    public sealed record Active(Job Job, List<Unit> Units, double Estimate, bool Estimated, DateTime EtaEnd);

    public sealed record Placement(Job Job, List<Unit> Units, double Estimate, bool Estimated, int Position,
                                   DateTime EtaStart, DateTime EtaEnd, DateTime Key, double Credit, double Used,
                                   double Ahead, double Penalty);

    public sealed record Plan(List<Active> Running, List<Placement> Queue, Dictionary<string, Usage> Usage);

    /// <param name="jobs">every job not finished yet, and those finished in the last WindowDays</param>
    /// <param name="whitelist">requesters never charged, case ignored</param>
    public static Plan Make(IReadOnlyList<Job> jobs, Estimator estimator, DateTime now, ISet<string> whitelist)
    {
        var usage = Used(jobs, now, whitelist);

        // the bench host is busy until the jobs on it end; one over its estimate ends any minute
        var clock = now;
        var running = new List<Active>();

        foreach (var job in jobs.Where(j => j.State is "dispatched" or "running").OrderBy(j => j.DispatchedAt))
        {
            var units = Units.Read(job.Units);
            var (estimate, estimated) = estimator.Job(job, units);

            var start = job.State == "running" && job.StartedAt != null ? job.StartedAt.Value : clock;
            var end = start.AddSeconds(estimate);

            if (end < clock.AddMinutes(2))
            {
                end = clock.AddMinutes(2);
            }

            running.Add(new Active(job, units, estimate, estimated, end));
            clock = end;
        }

        var waiting = jobs.Where(j => j.State == "queued")
                          .Select(j => (Job: j, Units: Units.Read(j.Units)))
                          .Select(c => (c.Job, c.Units, Estimate: estimator.Job(c.Job, c.Units)))
                          .ToList();

        var ahead = new Dictionary<string, double>(StringComparer.OrdinalIgnoreCase);
        var queue = new List<Placement>();

        while (waiting.Count > 0)
        {
            var best = -1;
            (int Pinned, DateTime When, DateTime Asked, string Id) bestKey = default;
            (double Credit, double Used, double Ahead, double Penalty) bestWhy = default;

            for (var i = 0; i < waiting.Count; i++)
            {
                var (job, units, _) = waiting[i];

                var charged = Charged(job, whitelist);
                var credit = Credited(units) ? CreditHours : 0;
                var used = charged ? usage.GetValueOrDefault(job.Requester)?.Decayed ?? 0 : 0;
                var mine = charged ? ahead.GetValueOrDefault(job.Requester) : 0;
                var penalty = charged && !job.Waived ? PenaltyPerHour * (used + mine) : 0;

                var key = job.BumpedAt != null
                        ? (0, job.BumpedAt.Value, job.RequestedAt, job.Id)
                        : (1, job.RequestedAt.AddHours(penalty - credit + job.OffsetHours), job.RequestedAt, job.Id);

                if (best < 0 || Before(key, bestKey))
                {
                    best = i;
                    bestKey = key;
                    bestWhy = (credit, used, mine, penalty);
                }
            }

            var pick = waiting[best];
            waiting.RemoveAt(best);

            var etaStart = clock;
            clock = clock.AddSeconds(pick.Estimate.Seconds);

            queue.Add(new Placement(pick.Job, pick.Units, pick.Estimate.Seconds, pick.Estimate.Estimated, queue.Count + 1,
                                    etaStart, clock, bestKey.When, bestWhy.Credit, bestWhy.Used, bestWhy.Ahead, bestWhy.Penalty));

            if (Charged(pick.Job, whitelist))
            {
                ahead[pick.Job.Requester] = ahead.GetValueOrDefault(pick.Job.Requester) + pick.Estimate.Seconds / 3600;
            }
        }

        return new Plan(running, queue, usage);
    }

    /// <summary>The bench host hours each requester's charged runs used in the window, and the same decayed.</summary>
    private static Dictionary<string, Usage> Used(IReadOnlyList<Job> jobs, DateTime now, ISet<string> whitelist)
    {
        var usage = new Dictionary<string, Usage>(StringComparer.OrdinalIgnoreCase);

        foreach (var job in jobs)
        {
            if (!Charged(job, whitelist) || job.StartedAt == null)
            {
                continue;
            }

            DateTime end;

            if (job.FinishedAt != null)
            {
                end = job.FinishedAt.Value;
            }
            else if (job.State == "running")
            {
                end = now;
            }
            else
            {
                continue;
            }

            if (end < now.AddDays(-WindowDays))
            {
                continue;
            }

            var hours = Math.Max(0, (end - job.StartedAt.Value).TotalHours);
            var weight = Math.Pow(0.5, Math.Max(0, (now - end).TotalHours) / HalfLifeHours);

            var had = usage.GetValueOrDefault(job.Requester) ?? new Usage(0, 0, 0);

            usage[job.Requester] = new Usage(had.Hours + hours, had.Decayed + hours * weight, had.Runs + 1);
        }

        return usage;
    }

    private static bool Before((int Pinned, DateTime When, DateTime Asked, string Id) a,
                               (int Pinned, DateTime When, DateTime Asked, string Id) b)
    {
        if (a.Pinned != b.Pinned) return a.Pinned < b.Pinned;
        if (a.When != b.When) return a.When < b.When;
        if (a.Asked != b.Asked) return a.Asked < b.Asked;

        return string.CompareOrdinal(a.Id, b.Id) < 0;
    }
}

/// <summary>A job's entries, kept as JSON in its row, camelCase as the platform's serializer writes it.</summary>
public static class Units
{
    public static List<Unit> Read(string json)
    {
        try
        {
            return Serializer.Json.Deserialize<List<Unit>>(string.IsNullOrEmpty(json) ? "[]" : json) ?? [];
        }
        catch (Exception e) when (e is not InvalidOperationException)
        {
            // JSON that does not read as units, which the serializer says with a JsonException a lambda cannot
            // name; an InvalidOperationException is the platform refusing the type or the size, and goes on up
            return [];
        }
    }

    public static string Write(List<Unit> units) => Serializer.Json.Serialize(units ?? []);
}
