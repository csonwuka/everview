using System.Text.Json;
using System.Web;

namespace Everview.Core;

public sealed record SearchPage(IReadOnlyList<Photo> Photos, int TotalPages);

/// <summary>Turns Unsplash search JSON into photos. Same rules as UnsplashProvider.swift.</summary>
public static class UnsplashDecoder
{
    public static SearchPage Decode(string json, int targetWidth)
    {
        using var doc = JsonDocument.Parse(json);
        var root = doc.RootElement;
        int totalPages = root.TryGetProperty("total_pages", out var tp) && tp.ValueKind == JsonValueKind.Number ? tp.GetInt32() : 0;
        var photos = new List<Photo>();
        if (root.TryGetProperty("results", out var results) && results.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in results.EnumerateArray())
            {
                int width = item.GetProperty("width").GetInt32();
                int height = item.GetProperty("height").GetInt32();
                // Landscape and big enough for a desktop.
                if (width <= height || width < 1600) continue;

                var urls = item.GetProperty("urls");
                var links = item.GetProperty("links");
                var user = item.GetProperty("user");
                photos.Add(new Photo(
                    Id: item.GetProperty("id").GetString()!,
                    Source: "Unsplash",
                    Width: width,
                    Height: height,
                    DownloadUrl: Sized(new Uri(urls.GetProperty("raw").GetString()!), Math.Min(targetWidth, width)),
                    PreviewUrl: new Uri(urls.GetProperty("regular").GetString()!),
                    ThumbUrl: new Uri(urls.GetProperty("small").GetString()!),
                    PageUrl: OptionalUri(links, "html") is { } page ? Referral(page) : null,
                    Photographer: user.GetProperty("name").GetString() ?? "",
                    PhotographerUrl: OptionalUri(user.GetProperty("links"), "html") is { } profile ? Referral(profile) : null));
            }
        }
        return new SearchPage(photos, totalPages);
    }

    /// <summary>Unsplash raw URLs accept imgix parameters for resizing.</summary>
    public static Uri Sized(Uri raw, int width)
    {
        var builder = new UriBuilder(raw);
        var query = HttpUtility.ParseQueryString(builder.Query);
        query["w"] = width.ToString();
        query["q"] = "85";
        query["fm"] = "jpg";
        query["fit"] = "max";
        builder.Query = query.ToString();
        return builder.Uri;
    }

    /// <summary>Unsplash asks apps to add UTM parameters to links back to the site.</summary>
    public static Uri Referral(Uri url)
    {
        var builder = new UriBuilder(url);
        var query = HttpUtility.ParseQueryString(builder.Query);
        query["utm_source"] = "everview";
        query["utm_medium"] = "referral";
        builder.Query = query.ToString();
        return builder.Uri;
    }

    private static Uri? OptionalUri(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? new Uri(value.GetString()!)
            : null;
}

/// <summary>Cleans search ideas from Gemini. Same rules as GeminiQueryExpander.clean in Swift.</summary>
public static class QueryCleaner
{
    public static List<string> Clean(IEnumerable<string> raw)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var result = new List<string>();
        foreach (var query in raw)
        {
            var trimmed = query.Trim();
            if (trimmed.Length > 80) trimmed = trimmed[..80];
            if (trimmed.Length == 0 || !seen.Add(trimmed)) continue;
            result.Add(trimmed);
            if (result.Count == 8) break;
        }
        return result;
    }
}
