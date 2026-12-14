import CryptoKit
import Foundation

/// The local copy of a book's actual file.
///
/// The reader opens a **local** publication, never the server's manifest. That is settled, not a
/// shortcut: the bundled Go Readium server only ever serves an exploded web publication
/// (`manifest.json` plus a route per resource) and has no endpoint for the original bytes at all,
/// so Ishi-Read's Next.js app grew `/api/books/download` specifically to fill that gap for the
/// Android client. Streaming a remote manifest resource-by-resource is the lightly-exercised path
/// in both toolkits and has no offline story; the Android build moved off it for exactly these
/// reasons, and its comment says so. iOS starts where Android ended up.
///
/// Phase 5 added the rest of it: byte progress, what is on disk, and the explicit delete.
public actor BookDownloadRepository {

    /// A download that completed but did not arrive whole.
    ///
    /// `URLSession` already fails a transfer cut off mid-flight, so this is the narrower case of
    /// a response that ended cleanly while being shorter than its own `Content-Length` -- a
    /// truncated file that would otherwise be renamed into place and then be a permanently broken
    /// book, re-opened from the cache every time and never re-fetched.
    public struct IncompleteDownload: Error, LocalizedError {
        public let expectedBytes: Int64
        public let receivedBytes: Int64

        public var errorDescription: String? {
            "The download was cut short (\(receivedBytes) of \(expectedBytes) bytes)."
        }
    }

    /// Where the files live. Shown by the settings screen's storage section.
    public nonisolated let directory: URL

    private let api: APIClient
    private var inFlight: [String: Task<URL, Error>] = [:]
    private var active: [String: DownloadProgress] = [:]
    private var observers: [UUID: AsyncStream<[DownloadProgress]>.Continuation] = [:]

    public init(api: APIClient, directory: URL? = nil) {
        self.api = api
        self.directory = directory ?? Self.defaultDirectory()
    }

    /// Application Support rather than Caches: iOS reclaims Caches under disk pressure whenever
    /// it likes, including while a book is open, and a publication whose file vanishes mid-read
    /// is a crash with no explanation. Android's equivalent uses `filesDir` for the same reason.
    /// Excluded from backup in `prepareDirectory()`, since every byte of it is re-downloadable.
    private static func defaultDirectory() -> URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Books", isDirectory: true)
    }

    // MARK: - What is already here

    /// The downloaded file for this book, whatever extension it ended up with, or nil.
    public func localFile(manifestURL: String) -> URL? {
        let key = Self.key(for: manifestURL)
        return contents().first { $0.deletingPathExtension().lastPathComponent == key }
    }

    public func isDownloaded(manifestURL: String) -> Bool {
        localFile(manifestURL: manifestURL) != nil
    }

    /// Which of these books are downloaded, in one directory listing rather than one per book.
    ///
    /// The "only downloaded" filter asks this about a whole library at once, and asking
    /// `isDownloaded` per cover turns a grid into an O(n) stat storm for every scroll.
    public func downloaded(from manifestURLs: some Sequence<String>) -> Set<String> {
        let present = Set(contents().map { $0.deletingPathExtension().lastPathComponent })
        return Set(manifestURLs.filter { present.contains(Self.key(for: $0)) })
    }

    // MARK: - Getting it here

    /// The local file, downloading it first if this book has never been read on this device.
    @discardableResult
    public func ensureDownloaded(manifestURL: String) async throws -> URL {
        if let local = localFile(manifestURL: manifestURL) { return local }
        return try await download(manifestURL: manifestURL)
    }

    /// Fetches the file even if a copy is already here, replacing it.
    ///
    /// Concurrent calls for the same book share one transfer. Without that, opening a book from a
    /// screen that was also prefetching it downloads it twice and the two land on the same
    /// destination path -- the second deleting the file the first just put there, conceivably
    /// while the navigator has it open.
    @discardableResult
    public func download(manifestURL: String) async throws -> URL {
        if let existing = inFlight[manifestURL] { return try await existing.value }

        let task = Task { try await self.performDownload(manifestURL: manifestURL) }
        inFlight[manifestURL] = task
        defer { inFlight[manifestURL] = nil }
        return try await task.value
    }

    private func performDownload(manifestURL: String) async throws -> URL {
        try prepareDirectory()

        // Published before the first byte arrives, so a ring appears the moment a download starts
        // rather than whenever the server gets round to answering.
        report(DownloadProgress(manifestURL: manifestURL, receivedBytes: 0, totalBytes: nil))
        defer { finish(manifestURL) }

        let downloaded = try await api.download(
            IshiAPI.downloadBook(manifestURL: manifestURL),
            onProgress: { [weak self] received, expected in
                // Delegate queue, not the actor: hop, which is also why `report` ignores an
                // update that moves backwards. These hops are ordered by nothing at all.
                Task { [weak self] in
                    await self?.report(
                        DownloadProgress(
                            manifestURL: manifestURL,
                            receivedBytes: received,
                            totalBytes: expected
                        )
                    )
                }
            }
        )
        // Moved below if all is well; this covers every path that is not.
        defer { try? FileManager.default.removeItem(at: downloaded.url) }

        // Short, not merely different. `Content-Length` counts the bytes *on the wire*, and a
        // self-hosted Ishi-Read very often sits behind a reverse proxy; the moment one of those
        // gzips a response, URLSession decompresses it transparently and the file on disk is
        // legitimately larger than the header said. Refusing on inequality would make every book
        // on such a server unopenable, which is a far worse failure than the one being guarded.
        let received = Self.size(of: downloaded.url) ?? 0
        if let expected = downloaded.expectedBytes, received < expected {
            throw IncompleteDownload(expectedBytes: expected, receivedBytes: received)
        }

        let destination = directory.appendingPathComponent(
            "\(Self.key(for: manifestURL)).\(Self.fileExtension(for: downloaded))"
        )
        // Both: an earlier copy may have a different extension (the server's file was replaced),
        // in which case removing only the destination would leave two files for one book.
        if let previous = localFile(manifestURL: manifestURL) {
            try? FileManager.default.removeItem(at: previous)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: downloaded.url, to: destination)

        // A last, complete report. The delegate's callbacks depend on how the response arrived --
        // one chunk or a hundred -- and a ring that stops at 97% because the final write landed
        // in the same packet as the close reads as a download that failed.
        report(
            DownloadProgress(
                manifestURL: manifestURL,
                receivedBytes: received,
                totalBytes: downloaded.expectedBytes ?? received
            )
        )

        Log.reader.info("downloaded a publication (\(received) bytes)")
        return destination
    }

    // MARK: - What is happening now

    /// Every download in flight, in no particular order.
    public func activeDownloads() -> [DownloadProgress] {
        Array(active.values)
    }

    /// The same list, pushed on every change, for a ring to follow.
    ///
    /// A stream rather than an `@Observable`: this is an actor, a SwiftUI view cannot observe it,
    /// and progress arrives on a `URLSession` queue rather than the main one. Android gets this
    /// from a `MutableStateFlow` the UI collects, which is the same shape.
    public func downloads() -> AsyncStream<[DownloadProgress]> {
        let (stream, continuation) = AsyncStream<[DownloadProgress]>.makeStream(of: [DownloadProgress].self)
        let id = UUID()
        observers[id] = continuation
        continuation.yield(activeDownloads())
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopWatching(id) }
        }
        return stream
    }

    private func stopWatching(_ id: UUID) {
        observers[id] = nil
    }

    private func report(_ progress: DownloadProgress) {
        // Progress hops onto this actor from a delegate queue, and nothing orders those hops --
        // so one can arrive *after* the download it belongs to has finished. Without this guard
        // that late hop re-adds the book to `active` with nothing left to remove it, and the ring
        // spins for the rest of the session.
        guard inFlight[progress.manifestURL] != nil else { return }
        // Same reordering, one step milder: an update with fewer bytes than the one already
        // published is an older one arriving late, and publishing it stutters the ring backwards.
        if let current = active[progress.manifestURL], current.receivedBytes > progress.receivedBytes {
            return
        }
        active[progress.manifestURL] = progress
        publish()
    }

    private func finish(_ manifestURL: String) {
        guard active.removeValue(forKey: manifestURL) != nil else { return }
        publish()
    }

    private func publish() {
        let snapshot = activeDownloads()
        for continuation in observers.values { continuation.yield(snapshot) }
    }

    // MARK: - Removing it

    /// Frees one book's storage. It is re-downloaded the next time it is opened.
    public func delete(manifestURL: String) {
        guard let local = localFile(manifestURL: manifestURL) else { return }
        try? FileManager.default.removeItem(at: local)
    }

    public func deleteAll() {
        for file in contents() { try? FileManager.default.removeItem(at: file) }
    }

    /// What the downloads are costing, for the settings screen to show before it offers to delete
    /// them. One directory listing, not one `stat` per book.
    public func storageUsed() -> StorageUsage {
        let files = contents()
        let bytes = files.reduce(Int64(0)) { total, file in total + (Self.size(of: file) ?? 0) }
        return StorageUsage(fileCount: files.count, bytes: bytes)
    }

    // MARK: - Filesystem

    /// A book is keyed by the SHA-256 of its manifest URL, as on Android.
    ///
    /// The manifest URL itself is the identity the whole server keys on, but it cannot be a
    /// filename: it is a URL whose path segment is a base64-encoded filesystem path, so it
    /// carries `/` and runs well past any sane name length. A hash is fixed-width, filename-safe,
    /// and needs no escaping rules to stay in sync with.
    private static func key(for manifestURL: String) -> String {
        SHA256.hash(data: Data(manifestURL.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private func contents() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
    }

    /// No partial file ever appears in this directory: `URLSession` downloads to its own
    /// temporary location and `performDownload` moves it in only once it is whole. Android had to
    /// write a `.part` file and rename it because it streamed bytes into the destination itself;
    /// here the move is the commit, so there is nothing to filter out of a listing.
    private func prepareDirectory() throws {
        var directory = self.directory
        guard !FileManager.default.fileExists(atPath: directory.path) else { return }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
    }

    private static func size(of url: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    /// Prefers the extension from the filename the server sent, so a local copy keeps whatever
    /// the publication actually is; falls back to the content type, then to EPUB -- which is both
    /// the commonest case and the one the server itself falls back to.
    private static func fileExtension(for file: DownloadedFile) -> String {
        if let filename = file.filename {
            let suffix = URL(fileURLWithPath: filename).pathExtension.lowercased()
            if !suffix.isEmpty { return suffix }
        }
        switch file.contentType {
        case "application/pdf": return "pdf"
        case "application/vnd.comicbook+zip": return "cbz"
        default: return "epub"
        }
    }
}

// MARK: - What a ring needs

/// One download in flight.
///
/// Keyed by manifest URL rather than by the hashed filename Android uses: every screen that would
/// draw a ring already has the book, and matching a cover to its download should not require
/// hashing anything.
public struct DownloadProgress: Sendable, Equatable, Identifiable {

    public let manifestURL: String
    public let receivedBytes: Int64
    /// Nil when the server sent no `Content-Length` -- a chunked response, or a proxy that
    /// re-encodes. The ring draws indeterminate rather than guessing.
    public let totalBytes: Int64?

    public var id: String { manifestURL }

    public init(manifestURL: String, receivedBytes: Int64, totalBytes: Int64?) {
        self.manifestURL = manifestURL
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
    }

    /// 0...1, or nil when there is no total to divide by.
    ///
    /// Clamped at 1: a gzipped response decompresses to more bytes than its `Content-Length`
    /// announced -- the same divergence `performDownload` refuses to treat as a truncation -- and
    /// an arc drawn past full wraps around and reads as a download starting over.
    public var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(receivedBytes) / Double(totalBytes))
    }
}

/// What the downloaded books take up on disk.
public struct StorageUsage: Sendable, Equatable {

    public let fileCount: Int
    public let bytes: Int64

    public init(fileCount: Int, bytes: Int64) {
        self.fileCount = fileCount
        self.bytes = bytes
    }

    public var isEmpty: Bool { fileCount == 0 }

    /// "1.4 GB", in the units the phone's own Settings app uses, so the two agree about the same
    /// files.
    public var formatted: String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
