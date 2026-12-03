import Foundation

public struct SearchPage: Sendable {
    public let photos: [Photo]
    public let totalPages: Int

    public init(photos: [Photo], totalPages: Int) {
        self.photos = photos
        self.totalPages = totalPages
    }
}

/// A photo search service.
public protocol PhotoSearching: Sendable {
    func search(_ query: String, page: Int) async throws -> SearchPage
    /// Called once a photo is actually set as a wallpaper.
    func registerUse(of photo: Photo) async
}

public enum ProviderError: LocalizedError, Sendable {
    case missingKey(String)

    public var errorDescription: String? {
        switch self {
        case .missingKey(let name): "Missing \(name). Add it to Config/Secrets.xcconfig and rebuild."
        }
    }
}

/// Unsplash search API: https://unsplash.com/documentation#search-photos
public struct UnsplashProvider: PhotoSearching {
    public let accessKey: String
    /// Pixel width to request for the wallpaper file (the widest connected screen).
    public let targetWidth: Int
    public let perPage: Int
    private let session: URLSession

    public init(accessKey: String, targetWidth: Int, perPage: Int = 15, session: URLSession = .shared) {
        self.accessKey = accessKey
        self.targetWidth = targetWidth
        self.perPage = perPage
        self.session = session
    }

    public func search(_ query: String, page: Int) async throws -> SearchPage {
        guard !accessKey.isEmpty else { throw ProviderError.missingKey("UNSPLASH_ACCESS_KEY") }

        var components = URLComponents(string: "https://api.unsplash.com/search/photos")!
        components.queryItems = [
            .init(name: "query", value: query),
            .init(name: "page", value: String(page)),
            .init(name: "per_page", value: String(perPage)),
            .init(name: "orientation", value: "landscape"),
            .init(name: "content_filter", value: "high"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        request.setValue("Client-ID \(accessKey)", forHTTPHeaderField: "Authorization")
        request.setValue("v1", forHTTPHeaderField: "Accept-Version")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HTTPError(service: "Unsplash", status: http.statusCode, body: String(decoding: data, as: UTF8.self))
        }
        return try Self.decode(data, targetWidth: targetWidth)
    }

    public func registerUse(of photo: Photo) async {
        guard let url = photo.downloadTrackingURL, !accessKey.isEmpty else { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Client-ID \(accessKey)", forHTTPHeaderField: "Authorization")
        _ = try? await session.data(for: request)
    }

    static func decode(_ data: Data, targetWidth: Int) throws -> SearchPage {
        struct Response: Decodable {
            let totalPages: Int
            let results: [Item]
        }
        struct Item: Decodable {
            struct URLs: Decodable { let raw: URL; let regular: URL; let small: URL }
            struct Links: Decodable { let html: URL?; let downloadLocation: URL? }
            struct User: Decodable {
                struct Links: Decodable { let html: URL? }
                let name: String
                let links: Links
            }
            let id: String
            let width: Int
            let height: Int
            let urls: URLs
            let links: Links
            let user: User
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(Response.self, from: data)

        let photos = response.results
            .filter { $0.width > $0.height && $0.width >= 1600 }
            .map { item in
                Photo(
                    id: item.id,
                    source: "Unsplash",
                    width: item.width,
                    height: item.height,
                    downloadURL: sized(item.urls.raw, width: min(targetWidth, item.width)),
                    previewURL: item.urls.regular,
                    thumbURL: item.urls.small,
                    pageURL: item.links.html.map(referral),
                    photographer: item.user.name,
                    photographerURL: item.user.links.html.map(referral),
                    downloadTrackingURL: item.links.downloadLocation
                )
            }
        return SearchPage(photos: photos, totalPages: response.totalPages)
    }

    /// Unsplash raw URLs accept imgix parameters for resizing.
    static func sized(_ raw: URL, width: Int) -> URL {
        var components = URLComponents(url: raw, resolvingAgainstBaseURL: false)!
        var items = components.queryItems ?? []
        items.removeAll { ["w", "q", "fm", "fit"].contains($0.name) }
        items += [
            .init(name: "w", value: String(width)),
            .init(name: "q", value: "85"),
            .init(name: "fm", value: "jpg"),
            .init(name: "fit", value: "max"),
        ]
        components.queryItems = items
        return components.url ?? raw
    }

    /// Unsplash asks apps to add UTM parameters to links back to the site.
    static func referral(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [
            .init(name: "utm_source", value: "everview"),
            .init(name: "utm_medium", value: "referral"),
        ]
        return components.url ?? url
    }
}
