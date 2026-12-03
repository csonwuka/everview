import Foundation

/// Talks to the Everview key server (`server/worker.js`) instead of calling Unsplash and Gemini
/// directly, so the app itself never contains API keys.
///
/// The server returns Unsplash's search JSON unchanged, so decoding is shared with `UnsplashProvider`.
public struct EverviewServerClient: PhotoSearching, QueryExpanding {
    public let baseURL: URL
    /// Pixel width to request for the wallpaper file (the widest connected screen).
    public let targetWidth: Int
    public let perPage: Int
    private let session: URLSession

    public init(baseURL: URL, targetWidth: Int, perPage: Int = 15, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.targetWidth = targetWidth
        self.perPage = perPage
        self.session = session
    }

    // MARK: - PhotoSearching

    public func search(_ query: String, page: Int) async throws -> SearchPage {
        let url = endpoint("search", query: [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "per_page", value: String(perPage)),
        ])
        let data = try await get(url)
        return try UnsplashProvider.decode(data, targetWidth: targetWidth)
    }

    public func registerUse(of photo: Photo) async {
        let url = endpoint("track", query: [URLQueryItem(name: "id", value: photo.id)])
        _ = try? await session.data(from: url)
    }

    // MARK: - QueryExpanding

    public func expand(_ description: String, avoiding: [String]) async throws -> [String] {
        var request = URLRequest(url: endpoint("expand"), timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(ExpandRequest(description: description, avoiding: avoiding))

        let (data, response) = try await session.data(for: request)
        try check(response, data)
        return GeminiQueryExpander.clean(try JSONDecoder().decode(ExpandResponse.self, from: data).queries)
    }

    // MARK: - Helpers

    private struct ExpandRequest: Encodable { let description: String; let avoiding: [String] }
    private struct ExpandResponse: Decodable { let queries: [String] }

    func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        return components.url!
    }

    private func get(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 20))
        try check(response, data)
        return data
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HTTPError(service: "Everview server", status: http.statusCode, body: String(decoding: data, as: UTF8.self))
        }
    }
}
