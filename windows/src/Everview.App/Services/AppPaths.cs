using System.Net.Http;
using System.Net.Http.Headers;

namespace Everview.App;

/// <summary>Where Everview keeps things, and the shared settings every part of the app uses.</summary>
public static class AppPaths
{
    /// <summary>The Everview key server (server/worker.js). It holds the API keys; this app has none.</summary>
    public static readonly Uri ServerUrl = new("https://everview.onwukasamm.workers.dev/");

    /// <summary>%LocalAppData%\Everview: settings, saved themes, log.</summary>
    public static string DataFolder { get; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Everview");

    /// <summary>Default photo folder: Pictures\Everview.</summary>
    public static string DefaultPhotosFolder { get; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyPictures), "Everview");

    public static HttpClient Http { get; } = CreateHttpClient();

    private static HttpClient CreateHttpClient()
    {
        var client = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
        client.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("Everview-Windows", "0.1.0"));
        return client;
    }
}

/// <summary>A small log file at %LocalAppData%\Everview\everview.log, useful when something goes wrong.</summary>
public static class Log
{
    private static readonly object Gate = new();
    public static string FilePath { get; } = Path.Combine(AppPaths.DataFolder, "everview.log");

    public static void Write(string message)
    {
        try
        {
            lock (Gate)
            {
                Directory.CreateDirectory(AppPaths.DataFolder);
                var info = new FileInfo(FilePath);
                if (info.Exists && info.Length > 1_000_000) info.Delete(); // keep it small
                File.AppendAllText(FilePath, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss}  {message}{Environment.NewLine}");
            }
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
