import AppKit
import os

/// Sets desktop pictures through the public NSWorkspace API.
///
/// macOS only lets apps set the picture for the Space (desktop) that is currently showing on each
/// display. To make the wallpaper follow the user, `AppState` calls `apply` again every time the
/// active Space changes. Screens that already show the right picture are skipped, so this is cheap.
@MainActor
struct WallpaperService {
    private let log = Logger(subsystem: "app.everview", category: "Wallpaper")

    /// Applies `files` to the connected screens: the first file to the main screen, the rest in order.
    /// With a single file every screen gets the same picture.
    /// - Parameter force: set when the fit option changed, so even screens with the right file are updated.
    func apply(_ files: [URL], fit: WallpaperFit, force: Bool = false) {
        guard !files.isEmpty else { return }
        let screens = NSScreen.screens
        for (index, screen) in screens.enumerated() {
            let file = files[index % files.count]
            let showing = NSWorkspace.shared.desktopImageURL(for: screen)
            if !force, showing?.standardizedFileURL == file.standardizedFileURL { continue }
            do {
                try NSWorkspace.shared.setDesktopImageURL(file, for: screen, options: fit.desktopOptions)
            } catch {
                log.error("Setting wallpaper failed on \(screen.localizedName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Widest screen in pixels, used to request suitably sized photos.
    static var targetPixelWidth: Int {
        let widest = NSScreen.screens.map { $0.frame.width * $0.backingScaleFactor }.max() ?? 2560
        return min(max(Int(widest), 1920), 5120)
    }
}
