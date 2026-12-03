import AppKit
import EverviewCore
import Observation

enum DisplayMode: String, CaseIterable, Identifiable {
    case same
    case each

    var id: String { rawValue }
    var label: String {
        switch self {
        case .same: "All, same photo"
        case .each: "Each, different photo"
        }
    }
}

enum WallpaperFit: String, CaseIterable, Identifiable {
    case fill, fit, stretch, center

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    var desktopOptions: [NSWorkspace.DesktopImageOptionKey: Any] {
        switch self {
        case .fill:
            [.imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, .allowClipping: true]
        case .fit:
            [.imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, .allowClipping: false,
             .fillColor: NSColor.black]
        case .stretch:
            [.imageScaling: NSImageScaling.scaleAxesIndependently.rawValue, .allowClipping: true]
        case .center:
            [.imageScaling: NSImageScaling.scaleNone.rawValue, .allowClipping: false, .fillColor: NSColor.black]
        }
    }
}

/// User preferences, persisted in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    static let keepChoices = [25, 50, 100, 0] // 0 = keep all

    var interval: RotationInterval { didSet { defaults.set(interval.rawValue, forKey: Keys.interval) } }
    var displayMode: DisplayMode { didSet { defaults.set(displayMode.rawValue, forKey: Keys.displayMode) } }
    var fit: WallpaperFit { didSet { defaults.set(fit.rawValue, forKey: Keys.fit) } }
    var saveDirectory: URL { didSet { defaults.set(saveDirectory.path, forKey: Keys.saveDirectory) } }
    var keepCount: Int { didSet { defaults.set(keepCount, forKey: Keys.keepCount) } }
    var lockScreenEnabled: Bool { didSet { defaults.set(lockScreenEnabled, forKey: Keys.lockScreenEnabled) } }

    private let defaults: UserDefaults

    private enum Keys {
        static let interval = "interval"
        static let displayMode = "displayMode"
        static let fit = "fit"
        static let saveDirectory = "saveDirectory"
        static let keepCount = "keepCount"
        static let lockScreenEnabled = "lockScreenEnabled"
    }

    static var defaultSaveDirectory: URL {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Everview", isDirectory: true)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        interval = defaults.string(forKey: Keys.interval).flatMap { RotationInterval(savedValue: $0) } ?? .oneDay
        displayMode = defaults.string(forKey: Keys.displayMode).flatMap(DisplayMode.init) ?? .same
        fit = defaults.string(forKey: Keys.fit).flatMap(WallpaperFit.init) ?? .fill
        saveDirectory = defaults.string(forKey: Keys.saveDirectory).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.defaultSaveDirectory
        keepCount = defaults.object(forKey: Keys.keepCount) as? Int ?? 50
        lockScreenEnabled = defaults.bool(forKey: Keys.lockScreenEnabled)
    }
}
