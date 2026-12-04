using System.Diagnostics;
using System.Drawing;
using System.Windows.Forms;
using Everview.Core;

namespace Everview.App;

/// <summary>
/// MILESTONE 1: the tray icon with a test menu, to check on a real PC that
/// photos arrive through the server, the wallpaper changes on every monitor and virtual desktop,
/// and whether Windows lets Everview set the lock screen.
/// Milestone 2 replaces the menu with the designed popover.
/// </summary>
public sealed class TrayIconController : IDisposable
{
    private const string TestTheme = "misty mountain lakes at dawn";

    private readonly NotifyIcon _icon;
    private readonly RotationEngine _engine;
    private readonly PhotoStore _store;
    private bool _busy;

    public TrayIconController()
    {
        _store = new PhotoStore(AppPaths.DefaultPhotosFolder, AppPaths.Http);
        var server = new EverviewServerClient(AppPaths.Http, AppPaths.ServerUrl, TargetPixelWidth());
        _engine = new RotationEngine(server, server, _store, Path.Combine(AppPaths.DataFolder, "wallpaper.json"));

        var menu = new ContextMenuStrip();
        menu.Items.Add("Next wallpaper (same on every monitor)", null, async (_, _) => await NextAsync(eachMonitor: false));
        menu.Items.Add("Next wallpaper (different on each monitor)", null, async (_, _) => await NextAsync(eachMonitor: true));
        menu.Items.Add("Apply current photo the classic way", null, (_, _) => ApplyClassic());
        menu.Items.Add("Set current photo as lock screen", null, async (_, _) => await LockScreenAsync());
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Open photos folder", null, (_, _) => Open(_store.Directory));
        menu.Items.Add("Open log", null, (_, _) => Open(Log.FilePath));
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add("Quit Everview", null, (_, _) => System.Windows.Application.Current.Shutdown());

        _icon = new NotifyIcon
        {
            Icon = LoadIcon(),
            Text = "Everview (test build)",
            ContextMenuStrip = menu,
            Visible = true,
        };
        _icon.MouseClick += (_, e) =>
        {
            // Left click opens the same menu for now (the popover comes in milestone 2).
            if (e.Button == MouseButtons.Left) ShowMenu();
        };

        Notify("Everview is running", "Right-click the sun in the tray to try it.");
    }

    // ---------- Test actions ----------

    private async Task NextAsync(bool eachMonitor)
    {
        if (_busy) return;
        _busy = true;
        try
        {
            var photo = _engine.Current is null || _engine.ThemeDescription != TestTheme
                ? await _engine.StartAsync(TestTheme)
                : await _engine.AdvanceAsync();
            if (photo?.LocalPath is null)
            {
                Notify("Couldn't get a photo", _engine.ErrorMessage ?? "Check your internet connection.");
                return;
            }

            var files = new List<string> { photo.LocalPath };
            if (eachMonitor)
            {
                for (int i = 1; i < WallpaperService.MonitorCount(); i++)
                    if (await _engine.TakeExtraAsync() is { LocalPath: { } extra }) files.Add(extra);
            }
            WallpaperService.Apply(files, WallpaperFit.Fill);
            Log.Write($"Applied {files.Count} photo(s): {string.Join(", ", files.Select(Path.GetFileName))}");
            Notify("Wallpaper changed", $"Photo by {photo.Photographer} on Unsplash");
        }
        catch (Exception error)
        {
            Log.Write("Next failed: " + error);
            Notify("Something went wrong", error.Message);
        }
        finally
        {
            _busy = false;
        }
    }

    private void ApplyClassic()
    {
        if (_engine.Current?.LocalPath is not { } file)
        {
            Notify("No photo yet", "Use “Next wallpaper” first.");
            return;
        }
        try
        {
            WallpaperService.ApplyClassic(file);
            Notify("Applied the classic way", "Check your other virtual desktops.");
        }
        catch (Exception error)
        {
            Log.Write("Classic apply failed: " + error);
            Notify("Something went wrong", error.Message);
        }
    }

    private async Task LockScreenAsync()
    {
        if (_engine.Current?.LocalPath is not { } file)
        {
            Notify("No photo yet", "Use “Next wallpaper” first.");
            return;
        }
        var result = await LockScreenService.TrySetAsync(file);
        Log.Write(result);
        Notify("Lock screen", result + " Press Windows+L to check.");
    }

    // ---------- Helpers ----------

    private void Notify(string title, string text) => _icon.ShowBalloonTip(4000, title, text, ToolTipIcon.None);

    private void ShowMenu()
    {
        // NotifyIcon only shows its menu on right-click; this private method shows it on left-click too.
        typeof(NotifyIcon).GetMethod("ShowContextMenu",
            System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)?.Invoke(_icon, null);
    }

    private static void Open(string path)
    {
        try
        {
            if (!File.Exists(path)) Directory.CreateDirectory(path);
            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
        }
        catch (Exception error)
        {
            Log.Write("Open failed: " + error);
        }
    }

    private static Icon LoadIcon()
    {
        var stream = System.Windows.Application.GetResourceStream(new Uri("pack://application:,,,/Assets/everview.ico"))?.Stream;
        return stream is null ? SystemIcons.Application : new Icon(stream, SystemInformation.SmallIconSize);
    }

    /// <summary>Widest screen in pixels, used to request suitably sized photos.</summary>
    private static int TargetPixelWidth()
    {
        int widest = Screen.AllScreens.Select(s => s.Bounds.Width).DefaultIfEmpty(2560).Max();
        return Math.Clamp(widest, 1920, 5120);
    }

    public void Dispose()
    {
        _icon.Visible = false;
        _icon.Dispose();
    }
}
