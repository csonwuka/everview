import Foundation

/// Produces a local file for a photo, downloading it if needed.
public protocol PhotoDownloading: Sendable {
    func localFile(for photo: Photo) async throws -> URL
}

/// Keeps downloaded wallpapers in a folder (default `~/Pictures/Everview`).
public final class PhotoStore: PhotoDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var _directory: URL
    private let session: URLSession
    private let fileManager = FileManager.default

    public init(directory: URL, session: URLSession = .shared) {
        _directory = directory
        self.session = session
    }

    public var directory: URL {
        get { lock.withLock { _directory } }
        set { lock.withLock { _directory = newValue } }
    }

    public func fileURL(for photo: Photo) -> URL {
        let safeID = photo.id.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? String($0) : "_" }
            .joined()
        return directory.appendingPathComponent("\(photo.source.lowercased())-\(safeID).jpg")
    }

    public func localFile(for photo: Photo) async throws -> URL {
        let destination = fileURL(for: photo)
        if fileManager.fileExists(atPath: destination.path) {
            touch(destination)
            return destination
        }
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let (temporary, response) = try await session.download(from: photo.downloadURL)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? fileManager.removeItem(at: temporary)
            throw HTTPError(service: photo.source, status: http.statusCode, body: "")
        }
        // Another download of the same photo may have finished first.
        if fileManager.fileExists(atPath: destination.path) {
            try? fileManager.removeItem(at: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
        return destination
    }

    /// Downloaded photos, newest first.
    public func storedFiles() -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "jpg" }
            .sorted { modificationDate($0) > modificationDate($1) }
    }

    public func storedSize() -> (count: Int, bytes: Int64) {
        let files = storedFiles()
        let bytes = files.reduce(Int64(0)) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return (files.count, bytes)
    }

    /// Deletes all but the newest `keep` photos. Files in `protecting` are never deleted.
    public func prune(keep: Int, protecting: Set<URL>) {
        let protectedPaths = Set(protecting.map(\.standardizedFileURL.path))
        let removable = storedFiles().filter { !protectedPaths.contains($0.standardizedFileURL.path) }
        let budget = max(0, keep - protectedPaths.count)
        for url in removable.dropFirst(budget) {
            try? fileManager.removeItem(at: url)
        }
    }

    public func clear(protecting: Set<URL>) {
        prune(keep: 0, protecting: protecting)
    }

    private func touch(_ url: URL) {
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
