import AppKit
import EverviewCore
import Observation
import os

/// The app's single source of truth: two rotation engines (wallpaper + lock screen), the scheduler,
/// and the services that touch the system.
@MainActor
@Observable
final class AppState {
    /// Which page the popover shows. Kept here (not in a view) so it survives the popover closing.
    enum Route: Equatable {
        case home
        case settings
    }

    enum Screen: Equatable {
        case firstRun
        case finding(progress: Double)
        case rotating
    }

    let settings: AppSettings
    let wallpaper: RotationEngine
    let lockScreen: RotationEngine
    let scheduler: Scheduler
    var route: Route = .home

    /// Number of photo jobs running right now (see `busy`).
    private(set) var activeWork = 0

    /// True while Everview is finding or changing photos. Drives the "sunrise" animation
    /// in the menu bar icon and the popover header.
    var isBusy: Bool {
        activeWork > 0 || wallpaper.isFinding || lockScreen.isFinding
    }

    @ObservationIgnored let store: PhotoStore
    @ObservationIgnored private let lockService = LockScreenService()
    @ObservationIgnored private let wallpaperService = WallpaperService()
    @ObservationIgnored private let log = Logger(subsystem: "app.everview", category: "App")
    /// Photos currently on screen besides the main one ("Each, different photo").
    private var extraScreenPhotos: [Photo] = []

    var screen: Screen {
        if case .finding(let progress) = wallpaper.phase { return .finding(progress: progress) }
        return wallpaper.current == nil ? .firstRun : .rotating
    }

    var errorMessage: String? {
        if case .failed(let message) = wallpaper.phase { return message }
        return nil
    }

    var lockErrorMessage: String? {
        if case .failed(let message) = lockScreen.phase { return message }
        return nil
    }

    init() {
        let settings = AppSettings()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Everview", isDirectory: true)
        let store = PhotoStore(directory: settings.saveDirectory)
        let searcher: PhotoSearching
        let expander: QueryExpanding?
        if let server = Secrets.serverURL {
            // Normal case: the key server does the searching, so this app holds no API keys.
            let client = EverviewServerClient(baseURL: server, targetWidth: WallpaperService.targetPixelWidth)
            searcher = client
            expander = client
        } else {
            // Development fallback: call Unsplash and Gemini directly with keys from Secrets.xcconfig.
            searcher = UnsplashProvider(
                accessKey: Secrets.unsplashAccessKey ?? "",
                targetWidth: WallpaperService.targetPixelWidth
            )
            expander = Secrets.geminiAPIKey.map { GeminiQueryExpander(apiKey: $0, model: Secrets.geminiModel) }
        }

        self.settings = settings
        self.store = store
        wallpaper = RotationEngine(searcher: searcher, expander: expander, downloader: store,
                                   persistenceURL: support.appendingPathComponent("wallpaper.json"))
        lockScreen = RotationEngine(searcher: searcher, expander: expander, downloader: store,
                                    persistenceURL: support.appendingPathComponent("lockscreen.json"))
        scheduler = Scheduler()

        if let server = Secrets.serverURL {
            log.info("Using Everview server \(server.absoluteString, privacy: .public)")
        } else {
            if Secrets.unsplashAccessKey == nil { log.error("No EVERVIEW_SERVER_HOST and no UNSPLASH_ACCESS_KEY set") }
            if Secrets.geminiAPIKey == nil { log.warning("GEMINI_API_KEY is not set; descriptions are searched as-is") }
        }

        scheduler.onFire = { [weak self] in Task { await self?.rotate() } }
        if wallpaper.isActive { scheduler.start(interval: settings.interval.seconds) }

        lockService.isEnabled = settings.lockScreenEnabled
        lockService.lockImage = { [weak self] in self?.lockScreen.current?.localURL }
        lockService.fit = { [weak self] in self?.settings.fit ?? .fill }
        lockService.restoreWallpaper = { [weak self] in self?.applyCurrentWallpaper() }
        lockService.start()

        // macOS only sets the wallpaper on the Space (desktop) that is showing, so re-apply it whenever
        // the user switches Space, wakes the Mac, or plugs in a display. Screens that already show the
        // right photo are skipped, so this is cheap.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyCurrentWallpaper() }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyCurrentWallpaper() }
        }

        Task { await resumeAfterLaunch() }
    }

    // MARK: - Wallpaper actions

    /// Starts (or replaces) the wallpaper theme.
    func start(_ description: String) async {
        await busy {
            let firstTheme = !wallpaper.isActive
            guard let photo = await wallpaper.start(description) else { return }
            extraScreenPhotos = await extrasForOtherScreens()
            apply(photo)
            if firstTheme {
                scheduler.start(interval: settings.interval.seconds)
            }
            scheduler.reschedule(interval: settings.interval.seconds)
            prune()
        }
    }

    func cancelFinding() {
        wallpaper.cancel()
    }

    func next() async {
        await rotate()
        scheduler.reschedule()
    }

    func previous() async {
        await busy {
            guard let photo = await wallpaper.goBack() else { return }
            apply(photo)
            scheduler.reschedule()
        }
    }

    func togglePause() {
        scheduler.isPaused ? scheduler.resume() : scheduler.pause()
    }

    func setInterval(_ interval: RotationInterval) {
        guard interval != settings.interval else { return }
        settings.interval = interval
        scheduler.reschedule(interval: interval.seconds)
    }

    /// Scheduled tick: next wallpaper, and a fresh lock screen photo for next time.
    private func rotate() async {
        await busy {
            if let photo = await wallpaper.advance() {
                extraScreenPhotos = await extrasForOtherScreens()
                apply(photo)
            }
            if settings.lockScreenEnabled, lockScreen.isActive {
                _ = await lockScreen.advance()
            }
            prune()
        }
    }

    /// How many sunrise loops to show at least when the wallpaper changes (7 × 2 s = 14 s).
    nonisolated static let wallpaperChangeLoops = 7

    /// Marks a piece of photo work as running, for the activity animation.
    ///
    /// Changing to an already-downloaded photo takes a fraction of a second, so the busy state is
    /// held for at least `minimumLoops` full animation loops, counted from when the work started.
    private func busy(minimumLoops: Int = wallpaperChangeLoops, _ work: () async -> Void) async {
        activeWork += 1
        let started = Date()
        await work()
        let minimum = SunriseGlyph.period * Double(minimumLoops)
        let remaining = minimum - Date().timeIntervalSince(started)
        if remaining > 0 {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                self?.activeWork -= 1
            }
        } else {
            activeWork -= 1
        }
    }

    private func extrasForOtherScreens() async -> [Photo] {
        guard settings.displayMode == .each else { return [] }
        var extras: [Photo] = []
        for _ in 1..<max(1, NSScreen.screens.count) {
            if let photo = await wallpaper.takeExtra() { extras.append(photo) }
        }
        return extras
    }

    private func apply(_ photo: Photo, force: Bool = false) {
        guard !lockService.isShowingLockImage else { return } // restored on unlock
        let files = ([photo] + extraScreenPhotos).compactMap(\.localURL)
        wallpaperService.apply(files, fit: settings.fit, force: force)
    }

    /// Re-applies the current photo. `force` also updates screens that already show it (fit changed).
    func applyCurrentWallpaper(force: Bool = false) {
        guard let current = wallpaper.current else { return }
        apply(current, force: force)
    }

    // MARK: - Lock screen

    func setLockScreenEnabled(_ enabled: Bool) {
        settings.lockScreenEnabled = enabled
        lockService.isEnabled = enabled
    }

    func setLockDescription(_ description: String) async {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != lockScreen.themeDescription else { return }
        // The lock screen photo isn't visible until the Mac locks, so one loop is enough here.
        await busy(minimumLoops: 1) {
            await lockScreen.start(trimmed)
            prune()
        }
    }

    // MARK: - Storage

    func changeSaveDirectory(to url: URL) {
        settings.saveDirectory = url
        store.directory = url
        Task {
            // Re-download what's on screen into the new folder.
            if await wallpaper.ensureCurrentLocal() != nil { applyCurrentWallpaper() }
            _ = await lockScreen.ensureCurrentLocal()
        }
    }

    func setKeepCount(_ count: Int) {
        settings.keepCount = count
        prune()
    }

    func clearDownloads() {
        store.clear(protecting: protectedFiles)
    }

    private var protectedFiles: Set<URL> {
        Set(([wallpaper.current, lockScreen.current] + extraScreenPhotos).compactMap { $0?.localURL })
    }

    private func prune() {
        guard settings.keepCount > 0 else { return }
        store.prune(keep: settings.keepCount, protecting: protectedFiles)
    }

    // MARK: - Launch

    private func resumeAfterLaunch() async {
        if wallpaper.isActive {
            if wallpaper.current == nil {
                // Quit while a theme was still being found.
                await start(wallpaper.themeDescription)
            } else if await wallpaper.ensureCurrentLocal() != nil {
                applyCurrentWallpaper()
            }
        }
        if lockScreen.isActive {
            if lockScreen.current == nil {
                await lockScreen.start(lockScreen.themeDescription)
            } else {
                _ = await lockScreen.ensureCurrentLocal()
            }
        }
    }
}
