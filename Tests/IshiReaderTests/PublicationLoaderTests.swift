import XCTest
import ReadiumShared
import ReadiumStreamer
@testable import IshiReader

/// The whole of opening a book, end to end: the server's bytes, a file on this device, a parsed
/// `Publication`. `ReadiumSmokeTests` proves the toolkit parses an EPUB at all;
/// `BookDownloadRepositoryTests` proves the file side. This is the join, and it is the part that
/// would otherwise only ever be exercised by tapping Read on a phone.
@MainActor
final class PublicationLoaderTests: XCTestCase {

    private var api: APIClient!
    private var downloads: BookDownloadRepository!
    private var loader: PublicationLoader!
    private var directory: URL!

    private let manifestURL = "/read/manifest/aGVsbG8%3D"

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()

        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PublicationLoaderTests-\(UUID().uuidString)")
        api = try await makeStubbedAPIClient()
        downloads = BookDownloadRepository(api: api, directory: directory)
        loader = PublicationLoader(downloads: downloads)
    }

    override func tearDown() async throws {
        StubURLProtocol.reset()
        try? FileManager.default.removeItem(at: directory)
        loader = nil
        downloads = nil
        api = nil
        try await super.tearDown()
    }

    private func serve(_ data: Data, filename: String, contentType: String) {
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": contentType,
                    "Content-Length": String(data.count),
                    "Content-Disposition": "attachment; filename=\"\(filename)\"",
                ]
            )!
            return .success((response, data))
        }
    }

    private func serveMinimalEPUB() throws {
        serve(try Fixture.data("minimal.epub"),
              filename: "minimal.epub",
              contentType: "application/epub+zip")
    }

    // MARK: -

    func testABookIsDownloadedAndParsedInOneCall() async throws {
        try serveMinimalEPUB()

        let publication = try await loader.open(manifestURL: manifestURL)

        XCTAssertEqual(publication.metadata.title, "A Minimal Book")
        XCTAssertEqual(publication.readingOrder.count, 2)
    }

    /// Readium sniffs a local asset's format partly from its name, so the extension the download
    /// settled on is load-bearing rather than cosmetic: this is the case where the server sends
    /// no filename at all and the content type is the only thing naming the file.
    func testABookNamedOnlyByItsContentTypeStillParses() async throws {
        let data = try Fixture.data("minimal.epub")
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "application/epub+zip",
                    "Content-Length": String(data.count),
                ]
            )!
            return .success((response, data))
        }

        let publication = try await loader.open(manifestURL: manifestURL)

        XCTAssertEqual(publication.metadata.title, "A Minimal Book")
    }

    /// Opening the same book twice is the ordinary case -- a reader is reopened far more often
    /// than it is opened -- and the second time must not touch the network.
    func testReopeningABookParsesTheLocalCopy() async throws {
        try serveMinimalEPUB()
        _ = try await loader.open(manifestURL: manifestURL)
        let requests = StubURLProtocol.received.count

        let publication = try await loader.open(manifestURL: manifestURL)

        XCTAssertEqual(publication.metadata.title, "A Minimal Book")
        XCTAssertEqual(StubURLProtocol.received.count, requests)
    }

    /// The offline path: a file already on disk opens with no server configured at all. If this
    /// needed the network it would mean a downloaded book could not be read on a plane, which is
    /// most of what downloading is for.
    func testAFileOnDiskOpensWithNoNetworkAtAll() async throws {
        try serveMinimalEPUB()
        let file = try await downloads.ensureDownloaded(manifestURL: manifestURL)
        StubURLProtocol.handler = { _ in .failure(URLError(.notConnectedToInternet)) }

        let publication = try await loader.open(file: file)

        XCTAssertEqual(publication.metadata.title, "A Minimal Book")
    }

    /// A server that answers with something that is not a publication must fail as a parse
    /// failure with a message worth showing, not as a crash or an empty book.
    func testSomethingThatIsNotAPublicationFailsWithAReadableMessage() async throws {
        serve(try Fixture.data("books.json"),
              filename: "books.json",
              contentType: "application/json")

        do {
            _ = try await loader.open(manifestURL: manifestURL)
            XCTFail("a JSON capture opened as a publication")
        } catch let failure as PublicationLoader.Failure {
            let message = try XCTUnwrap(failure.errorDescription)
            XCTAssertFalse(message.isEmpty)
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    /// A download failure has to reach the reader as the download's own error -- "couldn't reach
    /// the server" is advice, where a format error at this point would be a lie.
    func testAnUnreachableServerSurfacesAsSuch() async {
        StubURLProtocol.handler = { _ in .failure(URLError(.cannotConnectToHost)) }

        do {
            _ = try await loader.open(manifestURL: manifestURL)
            XCTFail("an unreachable server produced a publication")
        } catch let error as APIError {
            XCTAssertTrue(error.isUnreachable)
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }
}
