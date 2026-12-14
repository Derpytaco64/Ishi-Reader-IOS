import XCTest
@testable import IshiReader

/// Covers the file side of opening a book: what gets fetched, what it is named, and what is
/// refused. The parse side is `PublicationLoaderTests`.
final class BookDownloadRepositoryTests: XCTestCase {

    private var api: APIClient!
    private var downloads: BookDownloadRepository!
    private var directory: URL!

    /// A real EPUB rather than arbitrary bytes, so a test that asserts on the saved file is
    /// asserting the same thing the reader will later open.
    private var epub: Data!

    private let manifestURL = "/read/manifest/aGVsbG8%3D"
    private let otherManifestURL = "/read/manifest/d29ybGQ%3D"

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        epub = try Fixture.data("minimal.epub")

        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookDownloadRepositoryTests-\(UUID().uuidString)")
        api = try await makeStubbedAPIClient()
        downloads = BookDownloadRepository(api: api, directory: directory)
    }

    override func tearDown() async throws {
        StubURLProtocol.reset()
        try? FileManager.default.removeItem(at: directory)
        downloads = nil
        api = nil
        try await super.tearDown()
    }

    // MARK: - Stub

    /// Answers every request with these bytes and headers, the way `/api/books/download` does.
    private func serve(
        _ data: Data,
        filename: String? = nil,
        contentType: String? = nil,
        contentLength: Int64? = nil,
        status: Int = 200
    ) {
        var headers: [String: String] = [:]
        if let filename { headers["Content-Disposition"] = "attachment; filename=\"\(filename)\"" }
        if let contentType { headers["Content-Type"] = contentType }
        headers["Content-Length"] = String(contentLength ?? Int64(data.count))

        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            return .success((response, data))
        }
    }

    private func savedFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    // MARK: - Downloading

    func testADownloadedBookLandsOnDiskWithItsOwnBytes() async throws {
        serve(epub, filename: "minimal.epub", contentType: "application/epub+zip")

        let file = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        XCTAssertEqual(try Data(contentsOf: file), epub)
        XCTAssertEqual(file.pathExtension, "epub")
        XCTAssertEqual(file.deletingLastPathComponent().path, directory.path)
        XCTAssertEqual(savedFiles().count, 1)
    }

    /// The reader asks for a book every time it opens one, and a second open must not re-fetch
    /// it -- that is the whole point of keeping the file.
    func testASecondOpenUsesTheLocalCopyAndMakesNoRequest() async throws {
        serve(epub, filename: "minimal.epub")
        let first = try await downloads.ensureDownloaded(manifestURL: manifestURL)
        let requestsAfterFirst = StubURLProtocol.received.count

        let second = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        XCTAssertEqual(second, first)
        XCTAssertEqual(StubURLProtocol.received.count, requestsAfterFirst)
    }

    func testTheRequestCarriesTheManifestURLAsItsQuery() async throws {
        serve(epub, filename: "minimal.epub")

        _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        let url = try XCTUnwrap(XCTUnwrap(StubURLProtocol.received.last).url).absoluteString
        XCTAssertEqual(StubURLProtocol.received.last?.httpMethod, "GET")
        // Percent-encoded whole, `%` included: the manifest URL is itself already encoded, and a
        // round trip that decoded it once would key the download to a different book than every
        // other route does. See `Endpoint.queryValueAllowed`.
        XCTAssertEqual(
            url,
            "https://ishi.example.test/api/books/download"
                + "?manifestUrl=%2Fread%2Fmanifest%2FaGVsbG8%253D"
        )
    }

    func testTwoBooksDoNotShareAFile() async throws {
        serve(epub, filename: "minimal.epub")
        let first = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        serve(Data("a different book".utf8), filename: "other.epub")
        let second = try await downloads.ensureDownloaded(manifestURL: otherManifestURL)

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first), epub)
        XCTAssertEqual(savedFiles().count, 2)
    }

    /// Concurrent opens of the same book share one transfer, so the second never deletes a file
    /// the first has just put in place -- conceivably while the navigator holds it open.
    func testConcurrentDownloadsOfOneBookMakeOneRequest() async throws {
        serve(epub, filename: "minimal.epub")

        async let first = downloads.download(manifestURL: manifestURL)
        async let second = downloads.download(manifestURL: manifestURL)
        let (left, right) = try await (first, second)

        XCTAssertEqual(left, right)
        XCTAssertEqual(StubURLProtocol.received.count, 1)
    }

    // MARK: - Naming

    func testTheServersOwnFilenameDecidesTheExtension() async throws {
        // Percent-encoded, as `encodeURIComponent` leaves it -- a space here is `%20`, and taking
        // the extension without decoding first would be reading a name no filesystem ever had.
        serve(epub, filename: "A%20Comic%20Book.cbz", contentType: "application/octet-stream")

        let file = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        XCTAssertEqual(file.pathExtension, "cbz")
    }

    func testTheContentTypeIsTheFallbackWhenNoFilenameIsSent() async throws {
        serve(epub, contentType: "application/pdf")

        let file = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        XCTAssertEqual(file.pathExtension, "pdf")
    }

    /// `/api/books/download` answers `application/octet-stream` for anything not in its own table,
    /// and an extensionless `Content-Disposition` is possible too. EPUB is the right guess: it is
    /// the commonest case and the server's own fallback.
    func testAnUnrecognisableResponseIsTreatedAsAnEPUB() async throws {
        serve(epub, filename: "nameless", contentType: "application/octet-stream")

        let file = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        XCTAssertEqual(file.pathExtension, "epub")
    }

    func testRedownloadingReplacesACopyThatHadADifferentExtension() async throws {
        serve(epub, filename: "book.epub")
        _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        serve(Data("now a comic".utf8), filename: "book.cbz")
        let replaced = try await downloads.download(manifestURL: manifestURL)

        // One file, not two: a book with two local copies would resolve to whichever the
        // directory listed first.
        XCTAssertEqual(savedFiles(), [replaced.lastPathComponent])
        XCTAssertEqual(replaced.pathExtension, "cbz")
    }

    // MARK: - Refusals

    /// A response that ends cleanly but short would otherwise be renamed into place and become a
    /// permanently broken book: every later open reads the cached copy and never re-fetches.
    func testATruncatedDownloadIsRefusedAndLeavesNothingBehind() async {
        serve(epub, filename: "minimal.epub", contentLength: Int64(epub.count) + 1024)

        do {
            _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)
            XCTFail("a short download was accepted")
        } catch let failure as BookDownloadRepository.IncompleteDownload {
            XCTAssertEqual(failure.receivedBytes, Int64(epub.count))
            XCTAssertEqual(failure.expectedBytes, Int64(epub.count) + 1024)
        } catch {
            XCTFail("wrong error: \(error)")
        }

        XCTAssertEqual(savedFiles(), [])
    }

    /// The other direction is not a truncation and must be accepted: `Content-Length` counts
    /// compressed bytes, so any reverse proxy in front of Ishi-Read that gzips a response leaves
    /// the decompressed file on disk larger than the header declared.
    func testAFileLargerThanItsDeclaredLengthIsAccepted() async throws {
        serve(epub, filename: "minimal.epub", contentLength: 16)

        let file = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        XCTAssertEqual(try Data(contentsOf: file), epub)
    }

    func testAServerRefusalLeavesNoFile() async {
        serve(Data(#"{"error":"Publication file not found"}"#.utf8),
              contentType: "application/json",
              status: 404)

        do {
            _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)
            XCTFail("a 404 produced a book")
        } catch let error as APIError {
            XCTAssertEqual(error.httpStatus, 404)
        } catch {
            XCTFail("wrong error: \(error)")
        }

        XCTAssertEqual(savedFiles(), [])
        let isDownloaded = await downloads.isDownloaded(manifestURL: manifestURL)
        XCTAssertFalse(isDownloaded)
    }

    /// A failed download must not poison the cache: the next attempt has to try the server again
    /// rather than resolve to whatever the failure left.
    func testAFailedDownloadCanBeRetried() async throws {
        serve(Data(#"{"error":"nope"}"#.utf8), contentType: "application/json", status: 500)
        _ = try? await downloads.ensureDownloaded(manifestURL: manifestURL)

        serve(epub, filename: "minimal.epub")
        let file = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        XCTAssertEqual(try Data(contentsOf: file), epub)
    }

    // MARK: - Enumerating and removing

    func testWhatIsDownloadedIsAnsweredForAWholeLibraryAtOnce() async throws {
        serve(epub, filename: "minimal.epub")
        _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        let present = await downloads.downloaded(
            from: [manifestURL, otherManifestURL, "/read/manifest/never-opened"]
        )

        XCTAssertEqual(present, [manifestURL])
    }

    func testDeletingFreesTheFileAndTheBookIsFetchedAgain() async throws {
        serve(epub, filename: "minimal.epub")
        _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        await downloads.delete(manifestURL: manifestURL)
        XCTAssertEqual(savedFiles(), [])

        _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)
        XCTAssertEqual(StubURLProtocol.received.count, 2)
    }

    func testDeletingEverythingEmptiesTheDirectory() async throws {
        serve(epub, filename: "minimal.epub")
        _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)
        _ = try await downloads.ensureDownloaded(manifestURL: otherManifestURL)
        XCTAssertEqual(savedFiles().count, 2)

        await downloads.deleteAll()

        XCTAssertEqual(savedFiles(), [])
    }

    /// Nothing may touch the filesystem until something is actually downloaded -- the directory is
    /// created on first use, not on construction, so a user who never opens a book never gets one.
    func testTheDirectoryIsNotCreatedUntilItIsNeeded() async {
        let isDownloaded = await downloads.isDownloaded(manifestURL: manifestURL)

        XCTAssertFalse(isDownloaded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    // MARK: - Progress

    /// How many delegate callbacks a transfer produces depends on how the response arrived, and
    /// under a `URLProtocol` stub it is one. So what is asserted is the shape a ring depends on:
    /// something is published before the bytes arrive, the last word is a complete one, and the
    /// download stops being listed when it is done.
    func testADownloadIsAnnouncedStartedAndFinished() async throws {
        serve(epub, filename: "minimal.epub")
        let stream = await downloads.downloads()

        _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)

        var snapshots: [[DownloadProgress]] = []
        for await snapshot in stream {
            snapshots.append(snapshot)
            if snapshot.isEmpty && snapshots.count > 1 { break }
        }

        XCTAssertEqual(snapshots.first, [], "nothing was downloading when the watch began")
        XCTAssertEqual(snapshots.last, [], "and nothing is downloading now that it has finished")
        let reported = snapshots.compactMap { $0.first }
        XCTAssertFalse(reported.isEmpty, "a download that is never announced cannot be drawn")
        XCTAssertEqual(reported.map(\.manifestURL), Array(repeating: manifestURL, count: reported.count))
        XCTAssertEqual(reported.last?.receivedBytes, Int64(epub.count))
        XCTAssertEqual(reported.last?.fraction, 1)
    }

    func testNothingIsLeftListedWhenADownloadFails() async {
        serve(Data(), status: 500)

        _ = try? await downloads.download(manifestURL: manifestURL)

        let active = await downloads.activeDownloads()
        XCTAssertEqual(active, [])
    }

    func testAFractionNeedsATotalToDivideBy() {
        let unknown = DownloadProgress(manifestURL: "a", receivedBytes: 4_096, totalBytes: nil)
        XCTAssertNil(unknown.fraction, "a chunked response has no length, and a ring must not invent one")
    }

    /// A gzipping proxy makes the file legitimately larger than its announced length -- the same
    /// divergence `performDownload` refuses to call a truncation.
    func testAFractionIsClampedAtFull() {
        let overshoot = DownloadProgress(manifestURL: "a", receivedBytes: 120, totalBytes: 100)
        XCTAssertEqual(overshoot.fraction, 1)
    }

    // MARK: - Storage

    func testStorageUsageCountsTheFilesThatAreActuallyThere() async throws {
        serve(epub, filename: "minimal.epub")
        let empty = await downloads.storageUsed()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.bytes, 0)

        _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)
        _ = try await downloads.ensureDownloaded(manifestURL: otherManifestURL)

        let used = await downloads.storageUsed()
        XCTAssertEqual(used.fileCount, 2)
        XCTAssertEqual(used.bytes, Int64(epub.count) * 2)
        XCTAssertFalse(used.formatted.isEmpty)
    }
}
