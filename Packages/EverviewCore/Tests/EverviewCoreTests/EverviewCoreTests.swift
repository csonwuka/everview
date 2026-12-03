import Foundation
import Testing
@testable import EverviewCore

// MARK: - Fakes

private func makePhoto(_ id: String) -> Photo {
    let url = URL(string: "https://example.com/\(id).jpg")!
    return Photo(id: id, source: "Test", width: 4000, height: 2500,
                 downloadURL: url, previewURL: url, thumbURL: url, photographer: "Tester")
}

/// Each query has `pages` pages of `perPage` photos with ids like "<query>-<page>-<n>".
private final class FakeSearcher: PhotoSearching, @unchecked Sendable {
    let pages: Int
    let perPage: Int
    var searched: [String] = []
    var error: Error?

    init(pages: Int = 3, perPage: Int = 5) {
        self.pages = pages
        self.perPage = perPage
    }

    func search(_ query: String, page: Int) async throws -> SearchPage {
        if let error { throw error }
        searched.append(query)
        guard page <= pages else { return SearchPage(photos: [], totalPages: pages) }
        let photos = (0..<perPage).map { makePhoto("\(query)-\(page)-\($0)") }
        return SearchPage(photos: photos, totalPages: pages)
    }

    func registerUse(of photo: Photo) async {}
}

private struct FakeExpander: QueryExpanding {
    var result: [String] = ["a", "b", "c"]
    var fails = false

    func expand(_ description: String, avoiding: [String]) async throws -> [String] {
        if fails { throw URLError(.notConnectedToInternet) }
        return avoiding.isEmpty ? result : result.map { "\($0)2" }
    }
}

private struct FakeDownloader: PhotoDownloading {
    func localFile(for photo: Photo) async throws -> URL {
        URL(fileURLWithPath: "/tmp/everview-tests/\(photo.id).jpg")
    }
}

@MainActor
private func makeEngine(searcher: FakeSearcher = FakeSearcher(), expander: QueryExpanding? = FakeExpander()) -> RotationEngine {
    RotationEngine(searcher: searcher, expander: expander, downloader: FakeDownloader(), persistenceURL: nil)
}

// MARK: - RotationEngine

@MainActor
@Suite struct RotationEngineTests {
    @Test func startReturnsADownloadedPhoto() async {
        let engine = makeEngine()
        let photo = await engine.start("misty mountain lakes")
        #expect(photo != nil)
        #expect(photo?.localURL != nil)
        #expect(engine.phase == .ready)
        #expect(engine.current == photo)
        #expect(engine.queries == ["a", "b", "c", "misty mountain lakes"])
        #expect(!engine.upcoming.isEmpty)
    }

    @Test func advancingNeverRepeatsWithinATheme() async {
        let engine = makeEngine(searcher: FakeSearcher(pages: 10, perPage: 5))
        var ids: [String] = []
        if let first = await engine.start("ocean") { ids.append(first.id) }
        for _ in 0..<40 {
            if let next = await engine.advance() { ids.append(next.id) }
        }
        #expect(ids.count == 41)
        #expect(Set(ids).count == ids.count)
    }

    @Test func queueMixesQueries() async {
        let engine = makeEngine()
        _ = await engine.start("ocean")
        let firstFew = engine.upcoming.prefix(3).map { String($0.id.split(separator: "-")[0]) }
        #expect(Set(firstFew).count > 1)
    }

    @Test func goBackReturnsPreviousPhoto() async {
        let engine = makeEngine()
        let first = await engine.start("ocean")
        let second = await engine.advance()
        #expect(engine.canGoBack)
        let back = await engine.goBack()
        #expect(back == first)
        #expect(engine.current == first)
        #expect(engine.upcoming.first == second)
    }

    @Test func fallsBackToDescriptionWhenExpanderFails() async {
        let searcher = FakeSearcher()
        let engine = makeEngine(searcher: searcher, expander: FakeExpander(fails: true))
        _ = await engine.start("neon tokyo")
        #expect(engine.queries == ["neon tokyo"])
        #expect(searcher.searched.first == "neon tokyo")
    }

    @Test func worksWithoutAnExpander() async {
        let engine = makeEngine(expander: nil)
        let photo = await engine.start("dunes")
        #expect(photo != nil)
        #expect(engine.queries == ["dunes"])
    }

    @Test func keepsRotatingWhenResultsRunOut() async {
        // 1 query × 1 page × 3 photos, re-expansion adds one more query, then it recycles.
        let engine = makeEngine(searcher: FakeSearcher(pages: 1, perPage: 3), expander: FakeExpander(result: ["x"]))
        _ = await engine.start("x")
        var shown = 0
        for _ in 0..<20 where await engine.advance() != nil { shown += 1 }
        #expect(shown == 20)
    }

    @Test func searchFailureShowsAnError() async {
        let searcher = FakeSearcher()
        searcher.error = HTTPError(service: "Unsplash", status: 401, body: "")
        let engine = makeEngine(searcher: searcher)
        let photo = await engine.start("forests")
        #expect(photo == nil)
        if case .failed(let message) = engine.phase {
            #expect(message.contains("API key"))
        } else {
            Issue.record("expected failed phase, got \(engine.phase)")
        }
    }

    @Test func newThemeKeepsOldPhotoInHistory() async {
        let engine = makeEngine()
        let first = await engine.start("ocean")
        _ = await engine.start("forests")
        #expect(engine.themeDescription == "forests")
        #expect(engine.history.last == first)
    }

    @Test func persistsAndRestoresState() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("everview-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = RotationEngine(searcher: FakeSearcher(), expander: FakeExpander(), downloader: FakeDownloader(), persistenceURL: url)
        let photo = await engine.start("ocean")

        let restored = RotationEngine(searcher: FakeSearcher(), expander: FakeExpander(), downloader: FakeDownloader(), persistenceURL: url)
        #expect(restored.themeDescription == "ocean")
        #expect(restored.current == photo)
        #expect(restored.phase == .ready)
        #expect(restored.upcoming.count == engine.upcoming.count)
    }
}

// MARK: - Intervals

@Suite struct RotationIntervalTests {
    @Test func chipsAreInOrder() {
        #expect(RotationInterval.allCases.map(\.label) == ["30m", "1h", "3h", "6h", "12h", "1d", "1w"])
    }

    @Test func seconds() {
        #expect(RotationInterval.thirtyMinutes.seconds == 1_800)
        #expect(RotationInterval.threeHours.seconds == 10_800)
    }

    @Test func oldTwoHourSettingBecomesThreeHours() {
        #expect(RotationInterval(savedValue: "2h") == .threeHours)
        #expect(RotationInterval(savedValue: "1d") == .oneDay)
        #expect(RotationInterval(savedValue: "nonsense") == nil)
    }
}

// MARK: - Gemini parsing

@Suite struct QueryParsingTests {
    @Test func parsesPlainArray() {
        #expect(GeminiQueryExpander.parseQueries(#"["foggy lake", "alpine sunrise"]"#) == ["foggy lake", "alpine sunrise"])
    }

    @Test func parsesFencedJSON() {
        let text = "```json\n[\"rainy street\", \"neon signs\"]\n```"
        #expect(GeminiQueryExpander.parseQueries(text) == ["rainy street", "neon signs"])
    }

    @Test func parsesObjectWithQueries() {
        #expect(GeminiQueryExpander.parseQueries(#"{"queries": ["a b", "c d"]}"#) == ["a b", "c d"])
    }

    @Test func dedupesTrimsAndCaps() {
        let text = #"[" Lake ", "lake", "", "1", "2", "3", "4", "5", "6", "7", "8"]"#
        let result = GeminiQueryExpander.parseQueries(text)
        #expect(result.first == "Lake")
        #expect(result.count == 8)
    }

    @Test func garbageGivesEmpty() {
        #expect(GeminiQueryExpander.parseQueries("sorry, I can't help").isEmpty)
    }
}

// MARK: - Unsplash decoding

@Suite struct UnsplashDecodingTests {
    let json = """
    {"total": 2, "total_pages": 7, "results": [
      {"id": "abc", "width": 6000, "height": 4000,
       "urls": {"raw": "https://images.unsplash.com/photo-1?ixid=x", "regular": "https://images.unsplash.com/r", "small": "https://images.unsplash.com/s"},
       "links": {"html": "https://unsplash.com/photos/abc", "download_location": "https://api.unsplash.com/photos/abc/download"},
       "user": {"name": "Jane Doe", "links": {"html": "https://unsplash.com/@jane"}}},
      {"id": "tall", "width": 2000, "height": 3000,
       "urls": {"raw": "https://images.unsplash.com/photo-2", "regular": "https://images.unsplash.com/r2", "small": "https://images.unsplash.com/s2"},
       "links": {"html": null, "download_location": null},
       "user": {"name": "Sam", "links": {"html": null}}}
    ]}
    """

    @Test func decodesAndFiltersPortraitPhotos() throws {
        let page = try UnsplashProvider.decode(Data(json.utf8), targetWidth: 3024)
        #expect(page.totalPages == 7)
        #expect(page.photos.map(\.id) == ["abc"])
        let photo = try #require(page.photos.first)
        #expect(photo.photographer == "Jane Doe")
        #expect(photo.photographerURL?.absoluteString.contains("utm_source=everview") == true)
        let download = photo.downloadURL.absoluteString
        #expect(download.contains("w=3024"))
        #expect(download.contains("ixid=x"))
        #expect(photo.downloadTrackingURL != nil)
    }
}

// MARK: - PhotoStore

@Suite struct PhotoStoreTests {
    @Test func prunesOldestButKeepsProtected() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("everview-store-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PhotoStore(directory: dir)
        var files: [URL] = []
        for index in 0..<6 {
            let url = dir.appendingPathComponent("test-\(index).jpg")
            try Data([0]).write(to: url)
            // Older index = older file.
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: Double(index - 10) * 60)], ofItemAtPath: url.path)
            files.append(url)
        }

        store.prune(keep: 3, protecting: [files[0]])
        let remaining = Set(store.storedFiles().map(\.lastPathComponent))
        #expect(remaining == ["test-0.jpg", "test-5.jpg", "test-4.jpg"])

        store.clear(protecting: [files[5]])
        #expect(store.storedFiles().map(\.lastPathComponent) == ["test-5.jpg"])
    }
}

// MARK: - Everview server client

/// Answers requests from a closure instead of the network.
private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let (status, data) = Self.handler?(request) ?? (500, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// URLSession drops httpBody for URLProtocol; read it back from the stream.
private func bodyData(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open(); defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        if read <= 0 { break }
        data.append(buffer, count: read)
    }
    return data
}

@Suite(.serialized) struct ServerClientTests {
    let client: EverviewServerClient = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return EverviewServerClient(baseURL: URL(string: "https://everview.example.workers.dev")!,
                                    targetWidth: 2560, session: URLSession(configuration: config))
    }()

    @Test func searchCallsServerAndDecodesUnsplashJSON() async throws {
        let json = """
        {"total_pages": 3, "results": [{"id": "abc", "width": 6000, "height": 4000,
          "urls": {"raw": "https://images.unsplash.com/photo-1?ixid=x", "regular": "https://images.unsplash.com/r", "small": "https://images.unsplash.com/s"},
          "links": {"html": "https://unsplash.com/photos/abc", "download_location": "https://api.unsplash.com/photos/abc/download"},
          "user": {"name": "Jane", "links": {"html": "https://unsplash.com/@jane"}}}]}
        """
        StubURLProtocol.requests = []
        StubURLProtocol.handler = { _ in (200, Data(json.utf8)) }

        let page = try await client.search("misty lake", page: 2)
        #expect(page.photos.map(\.id) == ["abc"])
        #expect(page.totalPages == 3)
        let url = try #require(StubURLProtocol.requests.first?.url)
        #expect(url.path == "/search")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains(URLQueryItem(name: "query", value: "misty lake")))
        #expect(items.contains(URLQueryItem(name: "page", value: "2")))
        #expect(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func expandPostsDescriptionAndCleansQueries() async throws {
        StubURLProtocol.requests = []
        StubURLProtocol.handler = { _ in (200, Data(#"{"queries": [" foggy lake ", "Foggy Lake", "alpine dawn"]}"#.utf8)) }

        let queries = try await client.expand("misty lakes", avoiding: ["old"])
        #expect(queries == ["foggy lake", "alpine dawn"])
        let request = try #require(StubURLProtocol.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/expand")
        let sent = try JSONSerialization.jsonObject(with: bodyData(request)) as? [String: Any]
        #expect(sent?["description"] as? String == "misty lakes")
        #expect(sent?["avoiding"] as? [String] == ["old"])
    }

    @Test func serverErrorsBecomeHTTPErrors() async {
        StubURLProtocol.handler = { _ in (429, Data(#"{"error":"Too many requests"}"#.utf8)) }
        do {
            _ = try await client.search("dunes", page: 1)
            Issue.record("expected an error")
        } catch let error as HTTPError {
            #expect(error.status == 429)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func trackSendsOnlyThePhotoID() async {
        StubURLProtocol.requests = []
        StubURLProtocol.handler = { _ in (204, Data()) }
        let url = URL(string: "https://example.com/x.jpg")!
        await client.registerUse(of: Photo(id: "abc-123", source: "Unsplash", width: 1, height: 1,
                                           downloadURL: url, previewURL: url, thumbURL: url, photographer: "J"))
        let sent = StubURLProtocol.requests.first?.url
        #expect(sent?.path == "/track")
        #expect(sent?.query == "id=abc-123")
    }
}
