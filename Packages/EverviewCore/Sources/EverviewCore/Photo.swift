import Foundation

/// A photo found by a search provider. `localURL` is set once the full-size file is on disk.
public struct Photo: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    /// Display name of the source, e.g. "Unsplash".
    public let source: String
    public let width: Int
    public let height: Int
    /// Full-resolution file sized for the user's screens.
    public let downloadURL: URL
    /// ~1080px wide, used for the popover preview.
    public let previewURL: URL
    /// ~400px wide, used for the "Next" strip.
    public let thumbURL: URL
    public let pageURL: URL?
    public let photographer: String
    public let photographerURL: URL?
    /// Endpoint the provider asks us to ping when a photo is actually used (Unsplash API guideline).
    public let downloadTrackingURL: URL?
    public var localURL: URL?

    public init(
        id: String,
        source: String,
        width: Int,
        height: Int,
        downloadURL: URL,
        previewURL: URL,
        thumbURL: URL,
        pageURL: URL? = nil,
        photographer: String,
        photographerURL: URL? = nil,
        downloadTrackingURL: URL? = nil,
        localURL: URL? = nil
    ) {
        self.id = id
        self.source = source
        self.width = width
        self.height = height
        self.downloadURL = downloadURL
        self.previewURL = previewURL
        self.thumbURL = thumbURL
        self.pageURL = pageURL
        self.photographer = photographer
        self.photographerURL = photographerURL
        self.downloadTrackingURL = downloadTrackingURL
        self.localURL = localURL
    }

    // Identity is the provider id; the local file location doesn't make it a different photo.
    public static func == (lhs: Photo, rhs: Photo) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// How often the wallpaper changes. Raw values match the chip labels in the design.
public enum RotationInterval: String, CaseIterable, Codable, Identifiable, Sendable {
    case thirtyMinutes = "30m"
    case oneHour = "1h"
    case threeHours = "3h"
    case sixHours = "6h"
    case twelveHours = "12h"
    case oneDay = "1d"
    case oneWeek = "1w"

    public var id: String { rawValue }
    public var label: String { rawValue }

    /// Reads a saved value, mapping intervals that were removed to the closest current one.
    public init?(savedValue: String) {
        if savedValue == "2h" { self = .threeHours; return }
        self.init(rawValue: savedValue)
    }

    public var seconds: TimeInterval {
        switch self {
        case .thirtyMinutes: 1_800
        case .oneHour: 3_600
        case .threeHours: 10_800
        case .sixHours: 21_600
        case .twelveHours: 43_200
        case .oneDay: 86_400
        case .oneWeek: 604_800
        }
    }
}
