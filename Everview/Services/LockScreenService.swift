import AppKit
import os

/// EXPERIMENTAL: shows a different picture on the lock screen.
///
/// macOS has no public API for a separate lock screen image; since Sonoma the lock screen shows the
/// desktop picture. This service swaps the desktop picture to the lock screen photo when the screen
/// locks (or the screensaver starts / displays sleep, which usually precede locking) and puts the
/// wallpaper back on unlock. Check Console.app (subsystem `app.everview`, category `LockScreen`)
/// to see the events in order while testing.
@MainActor
final class LockScreenService {
    var isEnabled = false {
        didSet { if !isEnabled, isShowingLockImage { restore(reason: "disabled") } }
    }

    /// Returns the lock screen photo file to show, if one is ready.
    var lockImage: () -> URL? = { nil }
    var fit: () -> WallpaperFit = { .fill }
    /// Puts the normal wallpaper back.
    var restoreWallpaper: () -> Void = {}

    private(set) var isShowingLockImage = false
    private var isLocked = false
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let wallpaper = WallpaperService()
    private let log = Logger(subsystem: "app.everview", category: "LockScreen")

    func start() {
        guard observers.isEmpty else { return }
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter

        observe(distributed, "com.apple.screenIsLocked") { $0.isLocked = true; $0.show(reason: "locked") }
        observe(distributed, "com.apple.screenIsUnlocked") { $0.isLocked = false; $0.restore(reason: "unlocked") }
        observe(distributed, "com.apple.screensaver.didstart") { $0.show(reason: "screensaver started") }
        observe(distributed, "com.apple.screensaver.didstop") { service in
            // When the Mac was locked, the unlock notification restores the wallpaper instead.
            if !service.isLocked { service.restore(reason: "screensaver stopped") }
        }
        observe(workspace, NSWorkspace.screensDidSleepNotification.rawValue) { $0.show(reason: "displays slept") }
        observe(workspace, NSWorkspace.screensDidWakeNotification.rawValue) { service in
            // If waking didn't involve a lock, nothing else will restore the wallpaper.
            Task { @MainActor [weak service] in
                try? await Task.sleep(for: .seconds(3))
                guard let service, !service.isLocked else { return }
                service.restore(reason: "displays woke without lock")
            }
        }
    }

    private func observe(_ center: NotificationCenter, _ name: String, _ handler: @escaping @MainActor (LockScreenService) -> Void) {
        let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self)
            }
        }
        observers.append((center, token))
    }

    private func show(reason: String) {
        guard isEnabled, !isShowingLockImage, let file = lockImage() else { return }
        log.info("Showing lock screen photo (\(reason, privacy: .public))")
        wallpaper.apply([file], fit: fit())
        isShowingLockImage = true
    }

    private func restore(reason: String) {
        guard isShowingLockImage else { return }
        log.info("Restoring wallpaper (\(reason, privacy: .public))")
        isShowingLockImage = false
        restoreWallpaper()
    }

    deinit {
        for (center, token) in observers { center.removeObserver(token) }
    }
}
