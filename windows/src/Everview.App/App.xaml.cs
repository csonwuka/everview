using System.Windows;

namespace Everview.App;

/// <summary>App entry point: one instance only, then a tray icon.</summary>
public partial class App : Application
{
    private Mutex? _singleInstance;
    private TrayIconController? _tray;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _singleInstance = new Mutex(initiallyOwned: true, @"Local\Everview.SingleInstance", out bool isFirst);
        if (!isFirst)
        {
            // Everview is already running in the tray.
            Shutdown();
            return;
        }

        DispatcherUnhandledException += (_, args) =>
        {
            Log.Write("Unhandled: " + args.Exception);
            args.Handled = true;
        };

        Log.Write($"Everview {typeof(App).Assembly.GetName().Version} starting on {Environment.OSVersion}");
        _tray = new TrayIconController();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _tray?.Dispose();
        _singleInstance?.Dispose();
        base.OnExit(e);
    }
}
