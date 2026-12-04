using System.Runtime.InteropServices;

namespace Everview.App;

public enum WallpaperFit { Fill, Fit, Stretch, Center }

/// <summary>
/// Sets desktop pictures through Windows' official wallpaper API (IDesktopWallpaper),
/// which can give each monitor its own picture.
/// </summary>
public static class WallpaperService
{
    /// <summary>
    /// The first file goes to the first monitor, the rest in order. One file = every monitor gets it.
    /// </summary>
    public static void Apply(IReadOnlyList<string> files, WallpaperFit fit)
    {
        if (files.Count == 0) return;
        var wallpaper = (IDesktopWallpaper)new DesktopWallpaperClass();
        try
        {
            wallpaper.SetPosition(ToPosition(fit));
            if (files.Count == 1)
            {
                wallpaper.SetWallpaper(null, files[0]); // null = all monitors
                return;
            }
            int index = 0;
            foreach (var monitor in ConnectedMonitors(wallpaper))
            {
                wallpaper.SetWallpaper(monitor, files[index % files.Count]);
                index++;
            }
        }
        finally
        {
            Marshal.ReleaseComObject(wallpaper);
        }
    }

    /// <summary>
    /// The older Windows call (SystemParametersInfo). Same picture on every monitor. Kept as a
    /// comparison in milestone 1, because it may behave differently with virtual desktops.
    /// </summary>
    public static void ApplyClassic(string file)
    {
        const uint SPI_SETDESKWALLPAPER = 0x0014;
        const uint SPIF_UPDATEINIFILE = 0x01, SPIF_SENDCHANGE = 0x02;
        if (!SystemParametersInfo(SPI_SETDESKWALLPAPER, 0, file, SPIF_UPDATEINIFILE | SPIF_SENDCHANGE))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
    }

    public static int MonitorCount()
    {
        var wallpaper = (IDesktopWallpaper)new DesktopWallpaperClass();
        try { return ConnectedMonitors(wallpaper).Count; }
        finally { Marshal.ReleaseComObject(wallpaper); }
    }

    /// <summary>Monitors that are actually connected (the list also holds ones seen in the past).</summary>
    private static List<string> ConnectedMonitors(IDesktopWallpaper wallpaper)
    {
        var result = new List<string>();
        uint count = wallpaper.GetMonitorDevicePathCount();
        for (uint i = 0; i < count; i++)
        {
            var id = wallpaper.GetMonitorDevicePathAt(i);
            try
            {
                var rect = wallpaper.GetMonitorRECT(id);
                if (rect.Right - rect.Left > 0) result.Add(id);
            }
            catch (COMException) { /* not attached */ }
        }
        return result;
    }

    private static DesktopWallpaperPosition ToPosition(WallpaperFit fit) => fit switch
    {
        WallpaperFit.Fit => DesktopWallpaperPosition.Fit,
        WallpaperFit.Stretch => DesktopWallpaperPosition.Stretch,
        WallpaperFit.Center => DesktopWallpaperPosition.Center,
        _ => DesktopWallpaperPosition.Fill,
    };

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool SystemParametersInfo(uint action, uint param, string value, uint winIni);

    // ---- COM declarations for IDesktopWallpaper (shobjidl_core.h). Method order must match the header. ----

    private enum DesktopWallpaperPosition { Center = 0, Tile = 1, Stretch = 2, Fit = 3, Fill = 4, Span = 5 }

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }

    [ComImport, Guid("B92B56A9-8B55-4E14-9A89-0199BBB6F93B"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDesktopWallpaper
    {
        void SetWallpaper([MarshalAs(UnmanagedType.LPWStr)] string? monitorId, [MarshalAs(UnmanagedType.LPWStr)] string wallpaper);
        [return: MarshalAs(UnmanagedType.LPWStr)] string GetWallpaper([MarshalAs(UnmanagedType.LPWStr)] string? monitorId);
        [return: MarshalAs(UnmanagedType.LPWStr)] string GetMonitorDevicePathAt(uint monitorIndex);
        uint GetMonitorDevicePathCount();
        Rect GetMonitorRECT([MarshalAs(UnmanagedType.LPWStr)] string monitorId);
        void SetBackgroundColor(uint color);
        uint GetBackgroundColor();
        void SetPosition(DesktopWallpaperPosition position);
        DesktopWallpaperPosition GetPosition();
        void SetSlideshow(IntPtr items);
        IntPtr GetSlideshow();
        void SetSlideshowOptions(uint options, uint slideshowTick);
        void GetSlideshowOptions(out uint options, out uint slideshowTick);
        void AdvanceSlideshow([MarshalAs(UnmanagedType.LPWStr)] string? monitorId, uint direction);
        uint GetStatus();
        void Enable([MarshalAs(UnmanagedType.Bool)] bool enable);
    }

    [ComImport, Guid("C2CF3110-460E-4fc1-B9D0-8A1C0C9CC4BD")]
    private class DesktopWallpaperClass { }
}
