namespace Everview.Core;

/// <summary>A photo found by search. <see cref="LocalPath"/> is set once the full-size file is on disk.</summary>
/// <remarks>Same model as the Mac app's Photo.swift. Two photos are equal when their ids match.</remarks>
public sealed record Photo(
    string Id,
    string Source,
    int Width,
    int Height,
    Uri DownloadUrl,
    Uri PreviewUrl,
    Uri ThumbUrl,
    Uri? PageUrl,
    string Photographer,
    Uri? PhotographerUrl,
    string? LocalPath = null)
{
    public bool Equals(Photo? other) => other is not null && other.Id == Id;
    public override int GetHashCode() => Id.GetHashCode();
}

/// <summary>How often the wallpaper changes. Labels match the chips in the design.</summary>
public enum RotationInterval { ThirtyMinutes, OneHour, ThreeHours, SixHours, TwelveHours, OneDay, OneWeek }

public static class RotationIntervals
{
    public static readonly RotationInterval[] All = Enum.GetValues<RotationInterval>();

    public static string Label(this RotationInterval interval) => interval switch
    {
        RotationInterval.ThirtyMinutes => "30m",
        RotationInterval.OneHour => "1h",
        RotationInterval.ThreeHours => "3h",
        RotationInterval.SixHours => "6h",
        RotationInterval.TwelveHours => "12h",
        RotationInterval.OneDay => "1d",
        _ => "1w",
    };

    public static TimeSpan Duration(this RotationInterval interval) => interval switch
    {
        RotationInterval.ThirtyMinutes => TimeSpan.FromMinutes(30),
        RotationInterval.OneHour => TimeSpan.FromHours(1),
        RotationInterval.ThreeHours => TimeSpan.FromHours(3),
        RotationInterval.SixHours => TimeSpan.FromHours(6),
        RotationInterval.TwelveHours => TimeSpan.FromHours(12),
        RotationInterval.OneDay => TimeSpan.FromDays(1),
        _ => TimeSpan.FromDays(7),
    };

    /// <summary>Reads a saved label such as "1h"; unknown values give null.</summary>
    public static RotationInterval? FromLabel(string? label) =>
        All.Cast<RotationInterval?>().FirstOrDefault(i => i!.Value.Label() == label);
}

/// <summary>An HTTP failure with a readable message (shown in the popover).</summary>
public sealed class HttpStatusException(string service, int status) : Exception(Describe(service, status))
{
    public string Service { get; } = service;
    public int Status { get; } = status;

    private static string Describe(string service, int status) => status switch
    {
        401 or 403 => $"{service} refused the request (HTTP {status}).",
        429 => $"{service} is busy right now. Try again in a little while.",
        _ => $"{service} request failed (HTTP {status}).",
    };
}
