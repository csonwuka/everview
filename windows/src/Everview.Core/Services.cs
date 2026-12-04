using System.Net.Http.Json;
using System.Text.Json;

namespace Everview.Core;

/// <summary>A photo search service.</summary>
public interface IPhotoSearcher
{
    Task<SearchPage> SearchAsync(string query, int page, CancellationToken cancellationToken = default);
    /// <summary>Called once a photo is actually used as a wallpaper (Unsplash API rule).</summary>
    Task RegisterUseAsync(Photo photo);
}

/// <summary>Turns a free-text description into several photo-search queries.</summary>
public interface IQueryExpander
{
    Task<IReadOnlyList<string>> ExpandAsync(string description, IReadOnlyList<string> avoiding, CancellationToken cancellationToken = default);
}

/// <summary>Produces a local file for a photo, downloading it if needed.</summary>
public interface IPhotoDownloader
{
    Task<string> LocalFileAsync(Photo photo, CancellationToken cancellationToken = default);
}

/// <summary>
/// Talks to the Everview key server (server/worker.js), which holds the API keys,
/// so the app itself contains none. Same endpoints as EverviewServerClient.swift.
/// </summary>
public sealed class EverviewServerClient(HttpClient http, Uri baseUrl, int targetWidth, int perPage = 15)
    : IPhotoSearcher, IQueryExpander
{
    private const string Service = "Everview server";

    public async Task<SearchPage> SearchAsync(string query, int page, CancellationToken cancellationToken = default)
    {
        var url = Endpoint($"search?query={Uri.EscapeDataString(query)}&page={page}&per_page={perPage}");
        using var response = await http.GetAsync(url, cancellationToken);
        if (!response.IsSuccessStatusCode) throw new HttpStatusException(Service, (int)response.StatusCode);
        return UnsplashDecoder.Decode(await response.Content.ReadAsStringAsync(cancellationToken), targetWidth);
    }

    public async Task RegisterUseAsync(Photo photo)
    {
        try
        {
            using var _ = await http.GetAsync(Endpoint($"track?id={Uri.EscapeDataString(photo.Id)}"));
        }
        catch (HttpRequestException) { /* best effort */ }
    }

    public async Task<IReadOnlyList<string>> ExpandAsync(string description, IReadOnlyList<string> avoiding, CancellationToken cancellationToken = default)
    {
        using var response = await http.PostAsJsonAsync(Endpoint("expand"), new { description, avoiding }, cancellationToken);
        if (!response.IsSuccessStatusCode) throw new HttpStatusException(Service, (int)response.StatusCode);
        using var doc = JsonDocument.Parse(await response.Content.ReadAsStringAsync(cancellationToken));
        var queries = doc.RootElement.TryGetProperty("queries", out var q) && q.ValueKind == JsonValueKind.Array
            ? q.EnumerateArray().Select(e => e.GetString() ?? "")
            : [];
        return QueryCleaner.Clean(queries);
    }

    internal Uri Endpoint(string pathAndQuery) => new(baseUrl, pathAndQuery);
}

/// <summary>Keeps downloaded wallpapers in a folder (default Pictures\Everview). Same rules as PhotoStore.swift.</summary>
public sealed class PhotoStore(string directory, HttpClient http) : IPhotoDownloader
{
    public string Directory { get; set; } = directory;

    public string FilePath(Photo photo)
    {
        var safeId = new string(photo.Id.Select(c => char.IsLetterOrDigit(c) || c is '-' or '_' ? c : '_').ToArray());
        return Path.Combine(Directory, $"{photo.Source.ToLowerInvariant()}-{safeId}.jpg");
    }

    public async Task<string> LocalFileAsync(Photo photo, CancellationToken cancellationToken = default)
    {
        var destination = FilePath(photo);
        if (File.Exists(destination))
        {
            File.SetLastWriteTimeUtc(destination, DateTime.UtcNow); // keeps recently used photos when pruning
            return destination;
        }
        System.IO.Directory.CreateDirectory(Directory);
        using var response = await http.GetAsync(photo.DownloadUrl, cancellationToken);
        if (!response.IsSuccessStatusCode) throw new HttpStatusException(photo.Source, (int)response.StatusCode);

        var temporary = destination + ".part";
        await using (var file = File.Create(temporary))
        {
            await response.Content.CopyToAsync(file, cancellationToken);
        }
        // Another download of the same photo may have finished first.
        if (File.Exists(destination)) File.Delete(temporary);
        else File.Move(temporary, destination);
        return destination;
    }

    /// <summary>Downloaded photos, newest first.</summary>
    public List<FileInfo> StoredFiles() =>
        System.IO.Directory.Exists(Directory)
            ? new DirectoryInfo(Directory).GetFiles("*.jpg").OrderByDescending(f => f.LastWriteTimeUtc).ToList()
            : [];

    public (int Count, long Bytes) StoredSize()
    {
        var files = StoredFiles();
        return (files.Count, files.Sum(f => f.Length));
    }

    /// <summary>Deletes all but the newest <paramref name="keep"/> photos. Protected files are never deleted.</summary>
    public void Prune(int keep, IEnumerable<string> protecting)
    {
        var protectedPaths = new HashSet<string>(protecting.Select(Path.GetFullPath), StringComparer.OrdinalIgnoreCase);
        var removable = StoredFiles().Where(f => !protectedPaths.Contains(f.FullName)).ToList();
        int budget = Math.Max(0, keep - protectedPaths.Count);
        foreach (var file in removable.Skip(budget))
        {
            try { file.Delete(); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }

    public void Clear(IEnumerable<string> protecting) => Prune(0, protecting);
}
