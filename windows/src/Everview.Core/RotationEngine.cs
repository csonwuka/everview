using System.Text.Json;

namespace Everview.Core;

/// <summary>
/// Owns one theme (a description) and the queue of photos that match it.
/// The app runs two: one for the wallpaper and one for the lock screen.
/// </summary>
/// <remarks>
/// A port of RotationEngine.swift with the same rules. Like the Swift version (which runs on the main
/// actor), it expects to be used from one thread, the UI thread; awaits come back there.
/// </remarks>
public sealed class RotationEngine
{
    public enum EnginePhase { Idle, Finding, Ready, Failed }

    public EnginePhase Phase { get; private set; } = EnginePhase.Idle;
    /// <summary>0–1 while finding.</summary>
    public double Progress { get; private set; }
    public string? ErrorMessage { get; private set; }
    public string ThemeDescription { get; private set; } = "";
    public IReadOnlyList<string> Queries => _queries;
    public Photo? Current { get; private set; }
    public IReadOnlyList<Photo> Upcoming => _upcoming;
    public IReadOnlyList<Photo> History => _history;

    /// <summary>Keep this many photos queued; refill in the background below <see cref="LowWater"/>.</summary>
    public int QueueTarget { get; set; } = 20;
    public int LowWater { get; set; } = 8;
    public int HistoryLimit { get; set; } = 30;

    public bool IsActive => ThemeDescription.Length > 0;
    public bool CanGoBack => _history.Count > 0;
    public bool IsFinding => Phase == EnginePhase.Finding;

    /// <summary>Raised after any visible state changes (for the UI).</summary>
    public event Action? Changed;

    private readonly IPhotoSearcher _searcher;
    private readonly IQueryExpander? _expander;
    private readonly IPhotoDownloader _downloader;
    private readonly string? _persistencePath;

    private List<string> _queries = [];
    private List<Photo> _upcoming = [];
    private List<Photo> _history = [];
    private Dictionary<string, int> _nextPage = [];
    private HashSet<string> _exhausted = [];
    private HashSet<string> _seen = [];
    private int _queryCursor;
    private bool _didReexpand;
    /// <summary>Bumped when a theme starts or is cancelled; stale async work checks it and stops.</summary>
    private int _generation;
    private int? _refillingGeneration;
    private Task? _backgroundRefill;
    private Exception? _lastError;
    private Snapshot? _beforeStart;

    public RotationEngine(IPhotoSearcher searcher, IQueryExpander? expander, IPhotoDownloader downloader, string? persistencePath)
    {
        _searcher = searcher;
        _expander = expander;
        _downloader = downloader;
        _persistencePath = persistencePath;
        Load();
    }

    // ---------- Public API ----------

    /// <summary>Starts a new theme and returns its first photo, downloaded and ready to apply.</summary>
    public async Task<Photo?> StartAsync(string description)
    {
        var trimmed = description.Trim();
        if (trimmed.Length == 0) return null;

        int gen = ++_generation;
        if (!IsFinding) _beforeStart = TakeSnapshot();

        ThemeDescription = trimmed;
        _queries = [];
        _upcoming = [];
        _nextPage = [];
        _exhausted = [];
        _queryCursor = 0;
        _didReexpand = false;
        _lastError = null;
        SetFinding(0.1);

        var expanded = await ExpandQueriesAsync(trimmed, []);
        if (gen != _generation) return null;
        _queries = expanded.ToList();
        SetFinding(0.35);

        await RefillAsync(Math.Min(QueueTarget, 10), gen);
        if (gen != _generation) return null;
        if (_upcoming.Count == 0)
        {
            SetFailed(_lastError?.Message ?? $"No photos found for “{trimmed}”. Try another description.");
            return null;
        }
        SetFinding(0.7);

        var first = await PopNextDownloadedAsync();
        if (gen != _generation) return null;
        if (first is null)
        {
            SetFailed(_lastError?.Message ?? "Couldn't download photos. Check your connection.");
            return null;
        }
        if (Current is not null) PushHistory(Current);
        Current = first;
        Phase = EnginePhase.Ready;
        _beforeStart = null;
        Save();
        RefillInBackground();
        Prefetch();
        Notify();
        return first;
    }

    /// <summary>Cancels a theme that is still being found and goes back to the previous one.</summary>
    public void Cancel()
    {
        if (!IsFinding) return;
        _generation++;
        if (_beforeStart is not null) Restore(_beforeStart);
        else ClearState();
        _beforeStart = null;
        Phase = Current is null ? EnginePhase.Idle : EnginePhase.Ready;
        Notify();
    }

    /// <summary>Moves to the next photo in the queue.</summary>
    public async Task<Photo?> AdvanceAsync()
    {
        if (!IsActive || IsFinding) return null;
        int gen = _generation;
        if (_upcoming.Count < 2)
        {
            if (_backgroundRefill is not null) await _backgroundRefill;
            if (_upcoming.Count < 2) await RefillAsync(QueueTarget, gen);
        }
        if (gen != _generation) return null;
        var next = await PopNextDownloadedAsync();
        if (gen != _generation || next is null) return null;
        if (Current is not null) PushHistory(Current);
        Current = next;
        if (Phase == EnginePhase.Failed) Phase = EnginePhase.Ready;
        Save();
        RefillInBackground();
        Prefetch();
        Notify();
        return next;
    }

    /// <summary>Takes a queued photo without making it current (for extra displays).</summary>
    public async Task<Photo?> TakeExtraAsync()
    {
        if (!IsActive || IsFinding) return null;
        if (_upcoming.Count == 0 && _backgroundRefill is not null) await _backgroundRefill;
        var photo = await PopNextDownloadedAsync();
        Save();
        RefillInBackground();
        Notify();
        return photo;
    }

    /// <summary>Goes back to the previous photo, downloading it again if its file was pruned.</summary>
    public async Task<Photo?> GoBackAsync()
    {
        if (_history.Count == 0) return null;
        var previous = _history[^1];
        _history.RemoveAt(_history.Count - 1);
        try
        {
            previous = previous with { LocalPath = await _downloader.LocalFileAsync(previous) };
        }
        catch (Exception)
        {
            _history.Add(previous);
            return null;
        }
        if (Current is not null) _upcoming.Insert(0, Current);
        Current = previous;
        Save();
        Notify();
        return previous;
    }

    /// <summary>Makes sure the current photo's file still exists (it may have been cleared).</summary>
    public async Task<Photo?> EnsureCurrentLocalAsync()
    {
        if (Current is null) return null;
        try
        {
            Current = Current with { LocalPath = await _downloader.LocalFileAsync(Current) };
            return Current;
        }
        catch (Exception)
        {
            return null;
        }
    }

    public void ClearTheme()
    {
        _generation++;
        ClearState();
        Phase = EnginePhase.Idle;
        Save();
        Notify();
    }

    // ---------- Queue ----------

    private async Task<Photo?> PopNextDownloadedAsync()
    {
        while (_upcoming.Count > 0)
        {
            var photo = _upcoming[0];
            _upcoming.RemoveAt(0);
            _seen.Add(photo.Id);
            try
            {
                var used = photo with { LocalPath = await _downloader.LocalFileAsync(photo) };
                _ = _searcher.RegisterUseAsync(used);
                return used;
            }
            catch (Exception error)
            {
                _lastError = error;
            }
        }
        return null;
    }

    private void RefillInBackground()
    {
        if (_upcoming.Count >= LowWater || _refillingGeneration == _generation) return;
        _backgroundRefill = RefillAsync(QueueTarget, _generation);
    }

    private void Prefetch()
    {
        foreach (var photo in _upcoming.Take(2).ToList())
        {
            _ = Task.Run(async () =>
            {
                try { await _downloader.LocalFileAsync(photo); } catch (Exception) { }
            });
        }
    }

    /// <summary>Fetches pages round-robin across the theme's queries, interleaving results for variety.</summary>
    private async Task RefillAsync(int target, int gen)
    {
        if (_refillingGeneration == gen) return;
        _refillingGeneration = gen;
        try
        {
            int failures = 0, recycles = 0, rounds = 0;
            while (_upcoming.Count < target && failures < 3 && rounds < 12 && gen == _generation)
            {
                rounds++;
                var active = _queries.Where(q => !_exhausted.Contains(q)).ToList();

                if (active.Count == 0)
                {
                    if (!_didReexpand)
                    {
                        // Ask for fresh angles on the same theme.
                        _didReexpand = true;
                        var more = await ExpandQueriesAsync(ThemeDescription, _queries);
                        if (gen != _generation) return;
                        var known = new HashSet<string>(_queries, StringComparer.OrdinalIgnoreCase);
                        _queries.AddRange(more.Where(q => !known.Contains(q)));
                    }
                    else if (recycles < 2)
                    {
                        // Everything has been shown: allow repeats. First keep the most recent ones out
                        // (scaled to the pool so something is left), then, for tiny themes, all but the current.
                        recycles++;
                        _exhausted = [];
                        _nextPage = [];
                        var recent = recycles == 1
                            ? _history.TakeLast(Math.Min(10, _history.Count / 2)).Select(p => p.Id)
                            : [];
                        _seen = new HashSet<string>(recent);
                        if (Current is not null) _seen.Add(Current.Id);
                    }
                    else
                    {
                        return;
                    }
                    active = _queries.Where(q => !_exhausted.Contains(q)).ToList();
                    if (active.Count == 0) continue;
                }

                var batch = Enumerable.Range(0, Math.Min(3, active.Count))
                    .Select(i => active[(_queryCursor + i) % active.Count]).ToList();
                _queryCursor += batch.Count;

                var results = new List<IReadOnlyList<Photo>>();
                foreach (var query in batch)
                {
                    int page = _nextPage.GetValueOrDefault(query, 1);
                    try
                    {
                        var result = await _searcher.SearchAsync(query, page);
                        if (gen != _generation) return;
                        _nextPage[query] = page + 1;
                        if (result.Photos.Count == 0 || page >= result.TotalPages) _exhausted.Add(query);
                        results.Add(result.Photos);
                    }
                    catch (Exception error)
                    {
                        if (gen != _generation) return;
                        failures++;
                        _lastError = error;
                        if (error is HttpStatusException { Status: 401 or 403 }) return;
                    }
                }

                var queued = new HashSet<string>(_upcoming.Select(p => p.Id));
                if (Current is not null) queued.Add(Current.Id);
                foreach (var photo in Interleave(results))
                {
                    if (_seen.Contains(photo.Id) || !queued.Add(photo.Id)) continue;
                    _upcoming.Add(photo);
                }
            }
            if (gen == _generation)
            {
                Save();
                Notify();
            }
        }
        finally
        {
            if (_refillingGeneration == gen) _refillingGeneration = null;
        }
    }

    public static List<Photo> Interleave(IReadOnlyList<IReadOnlyList<Photo>> lists)
    {
        var result = new List<Photo>();
        int longest = lists.Count == 0 ? 0 : lists.Max(l => l.Count);
        for (int i = 0; i < longest; i++)
            foreach (var list in lists)
                if (i < list.Count) result.Add(list[i]);
        return result;
    }

    private async Task<IReadOnlyList<string>> ExpandQueriesAsync(string description, IReadOnlyList<string> avoiding)
    {
        if (_expander is null) return avoiding.Count == 0 ? [description] : [];
        try
        {
            var queries = await _expander.ExpandAsync(description, avoiding);
            if (queries.Count > 0)
            {
                // Keep the user's own words as one of the queries on the first pass.
                return avoiding.Count == 0 && !queries.Contains(description, StringComparer.OrdinalIgnoreCase)
                    ? [.. queries, description]
                    : queries;
            }
        }
        catch (Exception)
        {
            // Fall back to the description as typed.
        }
        return avoiding.Count == 0 ? [description] : [];
    }

    private void PushHistory(Photo photo)
    {
        _history.Add(photo);
        if (_history.Count > HistoryLimit) _history.RemoveRange(0, _history.Count - HistoryLimit);
    }

    private void SetFinding(double progress)
    {
        Phase = EnginePhase.Finding;
        Progress = progress;
        ErrorMessage = null;
        Notify();
    }

    private void SetFailed(string message)
    {
        Phase = EnginePhase.Failed;
        ErrorMessage = message;
        Notify();
    }

    private void ClearState()
    {
        ThemeDescription = "";
        _queries = [];
        _upcoming = [];
        Current = null;
        _history = [];
        _nextPage = [];
        _exhausted = [];
    }

    private void Notify() => Changed?.Invoke();

    // ---------- Persistence ----------

    private sealed record Snapshot(
        string ThemeDescription, List<string> Queries, Photo? Current, List<Photo> Upcoming, List<Photo> History,
        Dictionary<string, int> NextPage, List<string> Exhausted, List<string> Seen, int QueryCursor, bool DidReexpand);

    private Snapshot TakeSnapshot() => new(
        ThemeDescription, [.. _queries], Current, [.. _upcoming], [.. _history],
        new Dictionary<string, int>(_nextPage), [.. _exhausted], _seen.Take(5000).ToList(), _queryCursor, _didReexpand);

    private void Restore(Snapshot s)
    {
        ThemeDescription = s.ThemeDescription;
        _queries = [.. s.Queries];
        Current = s.Current;
        _upcoming = [.. s.Upcoming];
        _history = [.. s.History];
        _nextPage = new Dictionary<string, int>(s.NextPage);
        _exhausted = [.. s.Exhausted];
        _seen = [.. s.Seen];
        _queryCursor = s.QueryCursor;
        _didReexpand = s.DidReexpand;
    }

    private void Save()
    {
        if (_persistencePath is null) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_persistencePath)!);
            var temporary = _persistencePath + ".tmp";
            File.WriteAllText(temporary, JsonSerializer.Serialize(TakeSnapshot()));
            File.Move(temporary, _persistencePath, overwrite: true);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private void Load()
    {
        if (_persistencePath is null || !File.Exists(_persistencePath)) return;
        try
        {
            var saved = JsonSerializer.Deserialize<Snapshot>(File.ReadAllText(_persistencePath));
            if (saved is null) return;
            Restore(saved);
            Phase = Current is null ? EnginePhase.Idle : EnginePhase.Ready;
        }
        catch (Exception)
        {
            // A damaged state file just means starting fresh.
        }
    }
}
