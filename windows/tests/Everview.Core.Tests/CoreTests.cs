using System.Collections.Concurrent;
using System.Net;
using System.Text;
using Everview.Core;
using Xunit;

namespace Everview.Core.Tests;

// ---------- Fakes ----------

internal static class Fake
{
    public static Photo Photo(string id) =>
        new(id, "Test", 4000, 2500, new Uri($"https://example.com/{id}.jpg"), new Uri("https://example.com/p"),
            new Uri("https://example.com/t"), null, "Tester", null);
}

/// <summary>Each query has <c>pages</c> pages of <c>perPage</c> photos with ids "query-page-n".</summary>
internal sealed class FakeSearcher(int pages = 3, int perPage = 5) : IPhotoSearcher
{
    public List<string> Searched { get; } = [];
    public Exception? Error { get; set; }

    public async Task<SearchPage> SearchAsync(string query, int page, CancellationToken cancellationToken = default)
    {
        await Task.Yield();
        if (Error is not null) throw Error;
        Searched.Add(query);
        if (page > pages) return new SearchPage([], pages);
        return new SearchPage(Enumerable.Range(0, perPage).Select(n => Fake.Photo($"{query}-{page}-{n}")).ToList(), pages);
    }

    public Task RegisterUseAsync(Photo photo) => Task.CompletedTask;
}

internal sealed class FakeExpander(string[]? result = null, bool fails = false) : IQueryExpander
{
    private readonly string[] _result = result ?? ["a", "b", "c"];

    public async Task<IReadOnlyList<string>> ExpandAsync(string description, IReadOnlyList<string> avoiding, CancellationToken cancellationToken = default)
    {
        await Task.Yield();
        if (fails) throw new HttpRequestException("offline");
        return avoiding.Count == 0 ? _result : _result.Select(q => q + "2").ToList();
    }
}

internal sealed class FakeDownloader : IPhotoDownloader
{
    public async Task<string> LocalFileAsync(Photo photo, CancellationToken cancellationToken = default)
    {
        await Task.Yield();
        return Path.Combine(Path.GetTempPath(), "everview-tests", photo.Id + ".jpg");
    }
}

/// <summary>
/// Runs async code on one thread, like the app's UI thread, so the engine behaves exactly as in the app.
/// </summary>
internal sealed class SingleThreadContext : SynchronizationContext
{
    private readonly BlockingCollection<(SendOrPostCallback, object?)> _queue = [];

    public override void Post(SendOrPostCallback d, object? state)
    {
        try { _queue.Add((d, state)); } catch (InvalidOperationException) { /* finished */ }
    }

    public static void Run(Func<Task> work)
    {
        var previous = Current;
        var context = new SingleThreadContext();
        SetSynchronizationContext(context);
        try
        {
            var task = work();
            task.ContinueWith(_ => context._queue.CompleteAdding(), TaskScheduler.Default);
            foreach (var (callback, state) in context._queue.GetConsumingEnumerable()) callback(state);
            task.GetAwaiter().GetResult();
        }
        finally
        {
            SetSynchronizationContext(previous);
        }
    }
}

// ---------- RotationEngine ----------

public class RotationEngineTests
{
    private static RotationEngine Engine(FakeSearcher? searcher = null, IQueryExpander? expander = null, bool noExpander = false) =>
        new(searcher ?? new FakeSearcher(), noExpander ? null : expander ?? new FakeExpander(), new FakeDownloader(), null);

    [Fact]
    public void StartReturnsADownloadedPhoto() => SingleThreadContext.Run(async () =>
    {
        var engine = Engine();
        var photo = await engine.StartAsync("misty mountain lakes");
        Assert.NotNull(photo);
        Assert.NotNull(photo!.LocalPath);
        Assert.Equal(RotationEngine.EnginePhase.Ready, engine.Phase);
        Assert.Equal(photo, engine.Current);
        Assert.Equal(["a", "b", "c", "misty mountain lakes"], engine.Queries);
        Assert.NotEmpty(engine.Upcoming);
    });

    [Fact]
    public void AdvancingNeverRepeatsWithinATheme() => SingleThreadContext.Run(async () =>
    {
        var engine = Engine(new FakeSearcher(pages: 10, perPage: 5));
        var ids = new List<string>();
        if (await engine.StartAsync("ocean") is { } first) ids.Add(first.Id);
        for (int i = 0; i < 40; i++)
            if (await engine.AdvanceAsync() is { } next) ids.Add(next.Id);
        Assert.Equal(41, ids.Count);
        Assert.Equal(ids.Count, ids.Distinct().Count());
    });

    [Fact]
    public void QueueMixesQueries() => SingleThreadContext.Run(async () =>
    {
        var engine = Engine();
        await engine.StartAsync("ocean");
        var firstFew = engine.Upcoming.Take(3).Select(p => p.Id.Split('-')[0]).ToHashSet();
        Assert.True(firstFew.Count > 1);
    });

    [Fact]
    public void GoBackReturnsPreviousPhoto() => SingleThreadContext.Run(async () =>
    {
        var engine = Engine();
        var first = await engine.StartAsync("ocean");
        var second = await engine.AdvanceAsync();
        Assert.True(engine.CanGoBack);
        var back = await engine.GoBackAsync();
        Assert.Equal(first, back);
        Assert.Equal(first, engine.Current);
        Assert.Equal(second, engine.Upcoming[0]);
    });

    [Fact]
    public void FallsBackToDescriptionWhenExpanderFails() => SingleThreadContext.Run(async () =>
    {
        var searcher = new FakeSearcher();
        var engine = Engine(searcher, new FakeExpander(fails: true));
        await engine.StartAsync("neon tokyo");
        Assert.Equal(["neon tokyo"], engine.Queries);
        Assert.Equal("neon tokyo", searcher.Searched[0]);
    });

    [Fact]
    public void WorksWithoutAnExpander() => SingleThreadContext.Run(async () =>
    {
        var engine = Engine(noExpander: true);
        Assert.NotNull(await engine.StartAsync("dunes"));
        Assert.Equal(["dunes"], engine.Queries);
    });

    [Fact]
    public void KeepsRotatingWhenResultsRunOut() => SingleThreadContext.Run(async () =>
    {
        // 1 query × 1 page × 3 photos; re-expansion adds one more query, then it recycles.
        var engine = Engine(new FakeSearcher(pages: 1, perPage: 3), new FakeExpander(["x"]));
        await engine.StartAsync("x");
        int shown = 0;
        for (int i = 0; i < 20; i++)
            if (await engine.AdvanceAsync() is not null) shown++;
        Assert.Equal(20, shown);
    });

    [Fact]
    public void SearchFailureShowsAnError() => SingleThreadContext.Run(async () =>
    {
        var searcher = new FakeSearcher { Error = new HttpStatusException("Everview server", 429) };
        var engine = Engine(searcher);
        Assert.Null(await engine.StartAsync("forests"));
        Assert.Equal(RotationEngine.EnginePhase.Failed, engine.Phase);
        Assert.Contains("busy", engine.ErrorMessage);
    });

    [Fact]
    public void NewThemeKeepsOldPhotoInHistory() => SingleThreadContext.Run(async () =>
    {
        var engine = Engine();
        var first = await engine.StartAsync("ocean");
        await engine.StartAsync("forests");
        Assert.Equal("forests", engine.ThemeDescription);
        Assert.Equal(first, engine.History[^1]);
    });

    [Fact]
    public void CancelRestoresThePreviousTheme() => SingleThreadContext.Run(async () =>
    {
        var engine = Engine();
        var first = await engine.StartAsync("ocean");
        var pending = engine.StartAsync("forests"); // starts finding…
        engine.Cancel();                             // …and is cancelled straight away
        Assert.Null(await pending);
        Assert.Equal("ocean", engine.ThemeDescription);
        Assert.Equal(first, engine.Current);
        Assert.Equal(RotationEngine.EnginePhase.Ready, engine.Phase);
    });

    [Fact]
    public void PersistsAndRestoresState() => SingleThreadContext.Run(async () =>
    {
        var path = Path.Combine(Path.GetTempPath(), $"everview-{Guid.NewGuid()}.json");
        try
        {
            var engine = new RotationEngine(new FakeSearcher(), new FakeExpander(), new FakeDownloader(), path);
            var photo = await engine.StartAsync("ocean");

            var restored = new RotationEngine(new FakeSearcher(), new FakeExpander(), new FakeDownloader(), path);
            Assert.Equal("ocean", restored.ThemeDescription);
            Assert.Equal(photo, restored.Current);
            Assert.Equal(RotationEngine.EnginePhase.Ready, restored.Phase);
        }
        finally
        {
            File.Delete(path);
        }
    });
}

// ---------- Intervals and query cleanup ----------

public class SmallPartsTests
{
    [Fact]
    public void ChipsAreInOrder() =>
        Assert.Equal(["30m", "1h", "3h", "6h", "12h", "1d", "1w"], RotationIntervals.All.Select(i => i.Label()));

    [Fact]
    public void IntervalDurations()
    {
        Assert.Equal(TimeSpan.FromMinutes(30), RotationInterval.ThirtyMinutes.Duration());
        Assert.Equal(TimeSpan.FromHours(3), RotationInterval.ThreeHours.Duration());
        Assert.Equal(RotationInterval.OneDay, RotationIntervals.FromLabel("1d"));
        Assert.Null(RotationIntervals.FromLabel("2h"));
    }

    [Fact]
    public void CleanDedupesTrimsAndCaps()
    {
        var result = QueryCleaner.Clean([" Lake ", "lake", "", "1", "2", "3", "4", "5", "6", "7", "8"]);
        Assert.Equal("Lake", result[0]);
        Assert.Equal(8, result.Count);
    }
}

// ---------- Unsplash decoding ----------

public class UnsplashDecodingTests
{
    private const string Json = """
    {"total": 2, "total_pages": 7, "results": [
      {"id": "abc", "width": 6000, "height": 4000,
       "urls": {"raw": "https://images.unsplash.com/photo-1?ixid=x", "regular": "https://images.unsplash.com/r", "small": "https://images.unsplash.com/s"},
       "links": {"html": "https://unsplash.com/photos/abc", "download_location": "https://api.unsplash.com/photos/abc/download"},
       "user": {"name": "Jane Doe", "links": {"html": "https://unsplash.com/@jane"}}},
      {"id": "tall", "width": 2000, "height": 3000,
       "urls": {"raw": "https://images.unsplash.com/photo-2", "regular": "https://images.unsplash.com/r2", "small": "https://images.unsplash.com/s2"},
       "links": {"html": null, "download_location": null},
       "user": {"name": "Sam", "links": {"html": null}}}
    ]}
    """;

    [Fact]
    public void DecodesAndFiltersPortraitPhotos()
    {
        var page = UnsplashDecoder.Decode(Json, 3024);
        Assert.Equal(7, page.TotalPages);
        var photo = Assert.Single(page.Photos);
        Assert.Equal("abc", photo.Id);
        Assert.Equal("Jane Doe", photo.Photographer);
        Assert.Contains("utm_source=everview", photo.PhotographerUrl!.ToString());
        Assert.Contains("w=3024", photo.DownloadUrl.ToString());
        Assert.Contains("ixid=x", photo.DownloadUrl.ToString());
    }
}

// ---------- PhotoStore ----------

public class PhotoStoreTests
{
    [Fact]
    public void PrunesOldestButKeepsProtected()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"everview-store-{Guid.NewGuid()}");
        Directory.CreateDirectory(dir);
        try
        {
            var store = new PhotoStore(dir, new HttpClient());
            var files = new List<string>();
            for (int i = 0; i < 6; i++)
            {
                var path = Path.Combine(dir, $"test-{i}.jpg");
                File.WriteAllBytes(path, [0]);
                File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddMinutes(i - 10)); // older index = older file
                files.Add(path);
            }

            store.Prune(3, [files[0]]);
            Assert.Equal(new HashSet<string> { "test-0.jpg", "test-5.jpg", "test-4.jpg" },
                         store.StoredFiles().Select(f => f.Name).ToHashSet());

            store.Clear([files[5]]);
            Assert.Equal(["test-5.jpg"], store.StoredFiles().Select(f => f.Name));
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }
}

// ---------- Everview server client ----------

internal sealed class StubHandler(Func<HttpRequestMessage, (HttpStatusCode, string)> respond) : HttpMessageHandler
{
    public List<(HttpRequestMessage Request, string? Body)> Requests { get; } = [];

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var body = request.Content is null ? null : await request.Content.ReadAsStringAsync(cancellationToken);
        Requests.Add((request, body));
        var (status, content) = respond(request);
        return new HttpResponseMessage(status) { Content = new StringContent(content, Encoding.UTF8, "application/json") };
    }
}

public class ServerClientTests
{
    private static (EverviewServerClient, StubHandler) Client(Func<HttpRequestMessage, (HttpStatusCode, string)> respond)
    {
        var handler = new StubHandler(respond);
        var client = new EverviewServerClient(new HttpClient(handler), new Uri("https://everview.example.workers.dev/"), 2560);
        return (client, handler);
    }

    [Fact]
    public async Task SearchCallsServerAndDecodesUnsplashJson()
    {
        const string json = """
        {"total_pages": 3, "results": [{"id": "abc", "width": 6000, "height": 4000,
          "urls": {"raw": "https://images.unsplash.com/photo-1?ixid=x", "regular": "https://images.unsplash.com/r", "small": "https://images.unsplash.com/s"},
          "links": {"html": "https://unsplash.com/photos/abc"},
          "user": {"name": "Jane", "links": {"html": "https://unsplash.com/@jane"}}}]}
        """;
        var (client, handler) = Client(_ => (HttpStatusCode.OK, json));
        var page = await client.SearchAsync("misty lake", 2);

        Assert.Equal(["abc"], page.Photos.Select(p => p.Id));
        var url = handler.Requests[0].Request.RequestUri!;
        Assert.Equal("/search", url.AbsolutePath);
        Assert.Contains("query=misty%20lake", url.Query);
        Assert.Contains("page=2", url.Query);
        Assert.False(handler.Requests[0].Request.Headers.Contains("Authorization"));
    }

    [Fact]
    public async Task ExpandPostsDescriptionAndCleansQueries()
    {
        var (client, handler) = Client(_ => (HttpStatusCode.OK, """{"queries": [" foggy lake ", "Foggy Lake", "alpine dawn"]}"""));
        var queries = await client.ExpandAsync("misty lakes", ["old"]);

        Assert.Equal(["foggy lake", "alpine dawn"], queries);
        var (request, body) = handler.Requests[0];
        Assert.Equal(HttpMethod.Post, request.Method);
        Assert.Equal("/expand", request.RequestUri!.AbsolutePath);
        Assert.Contains("\"description\":\"misty lakes\"", body);
        Assert.Contains("\"avoiding\":[\"old\"]", body);
    }

    [Fact]
    public async Task ServerErrorsBecomeHttpStatusExceptions()
    {
        var (client, _) = Client(_ => ((HttpStatusCode)429, """{"error":"Too many requests"}"""));
        var error = await Assert.ThrowsAsync<HttpStatusException>(() => client.SearchAsync("dunes", 1));
        Assert.Equal(429, error.Status);
    }

    [Fact]
    public async Task TrackSendsOnlyThePhotoId()
    {
        var (client, handler) = Client(_ => (HttpStatusCode.NoContent, ""));
        await client.RegisterUseAsync(Fake.Photo("abc-123"));
        var url = handler.Requests[0].Request.RequestUri!;
        Assert.Equal("/track", url.AbsolutePath);
        Assert.Equal("?id=abc-123", url.Query);
    }
}
