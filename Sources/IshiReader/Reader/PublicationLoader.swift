import Foundation
import ReadiumShared
import ReadiumStreamer

/// Turns a book in the library into an open Readium `Publication`.
///
/// The whole of what the reader needs before it can render anything: get the file onto this
/// device (`BookDownloadRepository`), then parse it. Kept apart from the reader screen itself
/// because it is the one part of opening a book that can be exercised without a navigator, a
/// window, or a device -- `PublicationLoaderTests` runs this end to end against a stubbed server
/// and a real EPUB.
///
/// `@MainActor` because a `Publication` is not `Sendable` and is about to be handed to a
/// `UIViewController`; owning it on the main actor from the moment it exists avoids a lifetime
/// shared between two isolation domains. The expensive parts do not run here anyway -- Readium's
/// `retrieve` and `open` are `nonisolated async`, so they hop to the cooperative pool and the
/// main thread is only ever waiting.
@MainActor
public final class PublicationLoader {

    /// Why a book could not be opened, in the two vocabularies Readium answers in plus the one
    /// case that is this app's own fault.
    public enum Failure: Error, LocalizedError {
        /// The file is on disk but its path is not something Readium accepts as a file URL.
        case notAFileURL(URL)
        case retrieving(AssetRetrieveURLError)
        case opening(PublicationOpenError)

        /// Three outcomes, reached through both of Readium's error types. Nested one switch per
        /// enum rather than matching `.retrieving(.reading)` and friends in one: the patterns read
        /// no better and every case here belongs to another module.
        public var errorDescription: String? {
            switch self {
            case .notAFileURL:
                return Self.unopenablePlace
            case .retrieving(let error):
                switch error {
                case .formatNotSupported: return Self.unsupportedFormat
                case .schemeNotSupported: return Self.unopenablePlace
                case .reading: return Self.unreadableFile
                }
            case .opening(let error):
                switch error {
                case .formatNotSupported: return Self.unsupportedFormat
                case .reading: return Self.unreadableFile
                }
            }
        }

        private static let unopenablePlace =
            "This book's downloaded file is in a place that can't be opened."
        private static let unsupportedFormat = "This book is in a format this app can't open yet."
        /// Covers a truncated or corrupt file as well as a vanished one. Re-downloading is the fix
        /// for all of them, which is what deleting the local copy brings about.
        private static let unreadableFile =
            "This book's downloaded file couldn't be read. Try downloading it again."
    }

    private let downloads: BookDownloadRepository
    private let assets: AssetRetriever
    private let opener: PublicationOpener

    public init(downloads: BookDownloadRepository) {
        self.downloads = downloads
        let http = DefaultHTTPClient()
        self.assets = AssetRetriever(httpClient: http)
        // `EPUBParser` alone rather than `DefaultPublicationParser`: the latter also wants a
        // `PDFDocumentFactory` for a format this app does not open, and comics get their own
        // fixed-layout parser in Phase 7, which is where this grows a second parser.
        self.opener = PublicationOpener(parser: EPUBParser())
    }

    /// Downloads the book if this device does not have it, then parses it.
    ///
    /// - Parameter manifestURL: the book's `url` from the library -- the identity every server
    ///   route keys on, and what the position written back on close is keyed by too.
    public func open(manifestURL: String) async throws -> Publication {
        let file = try await downloads.ensureDownloaded(manifestURL: manifestURL)
        return try await open(file: file)
    }

    /// Parses a publication already on disk, with no network call of any kind.
    ///
    /// Separate from `open(manifestURL:)` so an offline open is a real path rather than a
    /// download that happens to fail: the caller can look for a local file first and come here
    /// directly, which is what Phase 5's fully-offline entry does.
    public func open(file: URL) async throws -> Publication {
        guard let fileURL = FileURL(url: file) else { throw Failure.notAFileURL(file) }

        let asset: Asset
        switch await assets.retrieve(url: fileURL) {
        case .success(let retrieved):
            asset = retrieved
        case .failure(let error):
            Log.reader.error(
                "asset retrieval failed: \(String(describing: error), privacy: .public)"
            )
            throw Failure.retrieving(error)
        }

        // `allowUserInteraction: false` because nothing here is DRM-protected: Ishi-Read serves a
        // user's own files. A prompt would be for credentials this app has no way to collect.
        switch await opener.open(asset: asset, allowUserInteraction: false) {
        case .success(let publication):
            return publication
        case .failure(let error):
            Log.reader.error(
                "publication open failed: \(String(describing: error), privacy: .public)"
            )
            throw Failure.opening(error)
        }
    }
}
