import Foundation
import Observation
import os

/// Owns one theme (a description) and the queue of photos that match it.
///
/// The app runs two engines: one for the desktop wallpaper and one for the lock screen.
/// The engine never touches the desktop itself; it hands back photos with a `localURL`.
@MainActor
@Observable
public final class RotationEngine {
    public enum Phase: Equatable, Sendable {
        case idle
        case finding(progress: Double)
        case ready
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var themeDescription = ""
    public private(set) var queries: [String] = []
    public private(set) var current: Photo?
    public private(set) var upcoming: [Photo] = []
    public private(set) var history: [Photo] = []

    /// Keep at least this many photos queued; refill in the background below `lowWater`.
    public var queueTarget = 20
    public var lowWater = 8
    public var historyLimit = 30

    public var isActive: Bool { !themeDescription.isEmpty }
    public var canGoBack: Bool { !history.isEmpty }
    public var isFinding: Bool { if case .finding = phase { true } else { false } }

    private let searcher: PhotoSearching
    private let expander: QueryExpanding?
    private let downloader: PhotoDownloading
    private let persistenceURL: URL?
    private let log = Logger(subsystem: "app.everview", category: "RotationEngine")

    private var nextPage: [String: Int] = [:]
    private var exhausted: Set<String> = []
    private var seen: Set<String> = []
    private var queryCursor = 0
    private var didReexpand = false
    /// Bumped whenever a new theme starts or one is cancelled; stale async work checks it and bails out.
    private var generation = 0
    /// Generation of the refill currently running, if any (one refill at a time per theme).
    private var refillingGeneration: Int?
    private var backgroundRefill: Task<Void, Never>?
    private var lastError: Error?
    private var beforeStart: Snapshot?

    public init(
        searcher: PhotoSearching,
        expander: QueryExpanding?,
        downloader: PhotoDownloading,
        persistenceURL: URL?
    ) {
        self.searcher = searcher
        self.expander = expander
        self.downloader = downloader
        self.persistenceURL = persistenceURL
        load()
    }

    // MARK: - Public API

    /// Starts a new theme and returns its first photo, downloaded and ready to apply.
    /// Returns nil if the theme was cancelled or no photo could be found.
    @discardableResult
    public func start(_ description: String) async -> Photo? {
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        generation += 1
        let gen = generation
        if !isFinding { beforeStart = snapshot() }

        themeDescription = trimmed
        queries = []
        upcoming = []
        nextPage = [:]
        exhausted = []
        queryCursor = 0
        didReexpand = false
        lastError = nil
        phase = .finding(progress: 0.1)

        let expanded = await expandQueries(trimmed, avoiding: [])
        guard gen == generation else { return nil }
        queries = expanded
        log.info("Theme “\(trimmed, privacy: .public)” → queries: \(expanded.joined(separator: " | "), privacy: .public)")
        phase = .finding(progress: 0.35)

        await refill(target: min(queueTarget, 10), generation: gen)
        guard gen == generation else { return nil }
        guard !upcoming.isEmpty else {
            phase = .failed(lastError?.localizedDescription ?? "No photos found for “\(trimmed)”. Try another description.")
            return nil
        }
        phase = .finding(progress: 0.7)

        guard let first = await popNextDownloaded(), gen == generation else {
            if gen == generation {
                phase = .failed(lastError?.localizedDescription ?? "Couldn't download photos. Check your connection.")
            }
            return nil
        }
        if let current { pushHistory(current) }
        current = first
        phase = .ready
        beforeStart = nil
        save()
        refillInBackground()
        prefetch()
        return first
    }

    /// Cancels a theme that is still being found and goes back to the previous theme.
    public func cancel() {
        guard isFinding else { return }
        generation += 1
        if let beforeStart { restore(beforeStart) } else { clearTheme() }
        beforeStart = nil
        phase = current == nil ? .idle : .ready
    }

    /// Moves to the next photo in the queue.
    public func advance() async -> Photo? {
        guard isActive, !isFinding else { return nil }
        let gen = generation
        if upcoming.count < 2 {
            await backgroundRefill?.value
            if upcoming.count < 2 { await refill(target: queueTarget, generation: gen) }
        }
        guard gen == generation, let next = await popNextDownloaded(), gen == generation else { return nil }
        if let current { pushHistory(current) }
        current = next
        if case .failed = phase { phase = .ready }
        save()
        refillInBackground()
        prefetch()
        return next
    }

    /// Takes a queued photo without making it `current` (used for extra displays).
    public func takeExtra() async -> Photo? {
        guard isActive, !isFinding else { return nil }
        if upcoming.isEmpty { await backgroundRefill?.value }
        let photo = await popNextDownloaded()
        save()
        refillInBackground()
        return photo
    }

    /// Goes back to the previously shown photo, re-downloading it if the file was pruned.
    public func goBack() async -> Photo? {
        guard var previous = history.popLast() else { return nil }
        do {
            previous.localURL = try await downloader.localFile(for: previous)
        } catch {
            history.append(previous)
            log.error("Could not restore previous photo: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        if let current { upcoming.insert(current, at: 0) }
        current = previous
        save()
        return previous
    }

    /// Makes sure the current photo's file still exists (it may have been cleared from disk).
    public func ensureCurrentLocal() async -> Photo? {
        guard var photo = current else { return nil }
        guard let file = try? await downloader.localFile(for: photo) else { return nil }
        photo.localURL = file
        current = photo
        return photo
    }

    public func clearTheme() {
        generation += 1
        themeDescription = ""
        queries = []
        upcoming = []
        current = nil
        history = []
        nextPage = [:]
        exhausted = []
        phase = .idle
        save()
    }

    // MARK: - Queue

    private func popNextDownloaded() async -> Photo? {
        while !upcoming.isEmpty {
            var photo = upcoming.removeFirst()
            seen.insert(photo.id)
            do {
                photo.localURL = try await downloader.localFile(for: photo)
                let used = photo
                let searcher = self.searcher
                Task.detached { await searcher.registerUse(of: used) }
                return photo
            } catch {
                lastError = error
                log.error("Download failed for \(photo.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return nil
    }

    private func refillInBackground() {
        guard upcoming.count < lowWater, refillingGeneration != generation else { return }
        let gen = generation
        backgroundRefill = Task { await refill(target: queueTarget, generation: gen) }
    }

    private func prefetch() {
        let next = Array(upcoming.prefix(2))
        let downloader = self.downloader
        Task.detached(priority: .utility) {
            for photo in next { _ = try? await downloader.localFile(for: photo) }
        }
    }

    /// Fetches pages round-robin across the theme's queries, interleaving results for variety.
    private func refill(target: Int, generation gen: Int) async {
        guard refillingGeneration != gen else { return }
        refillingGeneration = gen
        defer { if refillingGeneration == gen { refillingGeneration = nil } }

        var failures = 0
        var recycles = 0
        var rounds = 0
        while upcoming.count < target, failures < 3, rounds < 12, gen == generation {
            rounds += 1
            var active = queries.filter { !exhausted.contains($0) }

            if active.isEmpty {
                if !didReexpand {
                    // Ask for fresh angles on the same theme.
                    didReexpand = true
                    let more = await expandQueries(themeDescription, avoiding: queries)
                    guard gen == generation else { return }
                    let known = Set(queries.map { $0.lowercased() })
                    queries += more.filter { !known.contains($0.lowercased()) }
                } else if recycles < 2 {
                    // Everything has been shown: allow repeats. First keep the most recent ones out
                    // (scaled to the pool so something is left), then, for tiny themes, all but the current photo.
                    recycles += 1
                    exhausted = []
                    nextPage = [:]
                    let recent = recycles == 1 ? history.suffix(min(10, history.count / 2)).map(\.id) : []
                    seen = Set(recent + [current?.id].compactMap { $0 })
                } else {
                    return
                }
                active = queries.filter { !exhausted.contains($0) }
                if active.isEmpty { continue }
            }

            let batch = (0..<min(3, active.count)).map { active[(queryCursor + $0) % active.count] }
            queryCursor += batch.count

            var results: [[Photo]] = []
            for query in batch {
                let page = nextPage[query, default: 1]
                do {
                    let result = try await searcher.search(query, page: page)
                    guard gen == generation else { return }
                    nextPage[query] = page + 1
                    if result.photos.isEmpty || page >= result.totalPages { exhausted.insert(query) }
                    results.append(result.photos)
                } catch {
                    guard gen == generation else { return }
                    failures += 1
                    lastError = error
                    log.error("Search “\(query, privacy: .public)” failed: \(error.localizedDescription, privacy: .public)")
                    if let http = error as? HTTPError, [401, 403].contains(http.status) { return }
                    if error is ProviderError { return }
                }
            }

            var queued = Set(upcoming.map(\.id))
            if let current { queued.insert(current.id) }
            for photo in Self.interleave(results) where !seen.contains(photo.id) && !queued.contains(photo.id) {
                upcoming.append(photo)
                queued.insert(photo.id)
            }
        }
        if gen == generation { save() }
    }

    static func interleave(_ lists: [[Photo]]) -> [Photo] {
        var result: [Photo] = []
        let longest = lists.map(\.count).max() ?? 0
        for index in 0..<longest {
            for list in lists where index < list.count { result.append(list[index]) }
        }
        return result
    }

    private func expandQueries(_ description: String, avoiding: [String]) async -> [String] {
        guard let expander else { return avoiding.isEmpty ? [description] : [] }
        do {
            let queries = try await expander.expand(description, avoiding: avoiding)
            if !queries.isEmpty {
                // Keep the user's own words as one of the queries on the first pass.
                return avoiding.isEmpty && !queries.contains(where: { $0.caseInsensitiveCompare(description) == .orderedSame })
                    ? queries + [description]
                    : queries
            }
        } catch {
            log.error("Query expansion failed, using the description as-is: \(error.localizedDescription, privacy: .public)")
        }
        return avoiding.isEmpty ? [description] : []
    }

    private func pushHistory(_ photo: Photo) {
        history.append(photo)
        if history.count > historyLimit { history.removeFirst(history.count - historyLimit) }
    }

    // MARK: - Persistence

    private struct Snapshot: Codable {
        var themeDescription: String
        var queries: [String]
        var current: Photo?
        var upcoming: [Photo]
        var history: [Photo]
        var nextPage: [String: Int]
        var exhausted: [String]
        var seen: [String]
        var queryCursor: Int
        var didReexpand: Bool
    }

    private func snapshot() -> Snapshot {
        Snapshot(
            themeDescription: themeDescription, queries: queries, current: current, upcoming: upcoming,
            history: history, nextPage: nextPage, exhausted: Array(exhausted), seen: Array(seen.prefix(5_000)),
            queryCursor: queryCursor, didReexpand: didReexpand
        )
    }

    private func restore(_ s: Snapshot) {
        themeDescription = s.themeDescription
        queries = s.queries
        current = s.current
        upcoming = s.upcoming
        history = s.history
        nextPage = s.nextPage
        exhausted = Set(s.exhausted)
        seen = Set(s.seen)
        queryCursor = s.queryCursor
        didReexpand = s.didReexpand
    }

    private func save() {
        guard let persistenceURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: persistenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot()).write(to: persistenceURL, options: .atomic)
        } catch {
            log.error("Saving state failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func load() {
        guard let persistenceURL,
              let data = try? Data(contentsOf: persistenceURL),
              let saved = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        restore(saved)
        phase = current == nil ? .idle : .ready
    }
}
