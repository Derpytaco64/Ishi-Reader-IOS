import XCTest
import ReadiumNavigator
@testable import IshiReader

/// Opening a book, from the tap on Read to a navigator that exists.
///
/// Constructing an `EPUBNavigatorViewController` is the part worth testing headlessly: it throws,
/// it is the only thing between a parsed publication and a page on screen, and with no Mac in the
/// loop a failure there would otherwise first show up as a blank reader on a phone.
@MainActor
final class ReaderViewModelTests: XCTestCase {

    private var api: APIClient!
    private var directory: URL!
    private var model: ReaderViewModel!

    private let book = Book(
        title: "A Minimal Book",
        author: "Fixture Author",
        cover: "",
        url: "/read/manifest/aGVsbG8%3D"
    )

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()

        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderViewModelTests-\(UUID().uuidString)")
        api = try await makeStubbedAPIClient()
        model = ReaderViewModel(
            book: book,
            loader: PublicationLoader(
                downloads: BookDownloadRepository(api: api, directory: directory)
            )
        )
    }

    override func tearDown() async throws {
        StubURLProtocol.reset()
        try? FileManager.default.removeItem(at: directory)
        model = nil
        api = nil
        try await super.tearDown()
    }

    private func serve(_ name: String, contentType: String) throws {
        let data = try Fixture.data(name)
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": contentType,
                    "Content-Length": String(data.count),
                    "Content-Disposition": "attachment; filename=\"\(name)\"",
                ]
            )!
            return .success((response, data))
        }
    }

    // MARK: - Opening

    func testOpeningABookProducesANavigator() async throws {
        try serve("minimal.epub", contentType: "application/epub+zip")

        await model.load()

        XCTAssertNotNil(model.navigator)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    /// The screen's `.task` can run again on a reappearance, and rebuilding the navigator there
    /// would throw away the reader's place in the book.
    func testLoadingAgainKeepsTheNavigatorItAlreadyHas() async throws {
        try serve("minimal.epub", contentType: "application/epub+zip")
        await model.load()
        let first = try XCTUnwrap(model.navigator)
        let requests = StubURLProtocol.received.count

        await model.load()

        XCTAssertTrue(model.navigator === first)
        XCTAssertEqual(StubURLProtocol.received.count, requests)
    }

    // MARK: - Failing

    func testAnUnreachableServerLeavesAMessageAndNoNavigator() async {
        StubURLProtocol.handler = { _ in .failure(URLError(.cannotConnectToHost)) }

        await model.load()

        XCTAssertNil(model.navigator)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.errorMessage, "Couldn't reach the server.")
    }

    /// The message has to be the download's own, not a generic one: "couldn't reach the server"
    /// and "this book is in a format this app can't open" lead to completely different actions.
    func testAFileThatIsNotAPublicationSaysSo() async throws {
        try serve("books.json", contentType: "application/json")

        await model.load()

        XCTAssertNil(model.navigator)
        let message = try XCTUnwrap(model.errorMessage)
        XCTAssertFalse(message.isEmpty)
        XCTAssertNotEqual(message, "Couldn't reach the server.")
    }

    /// Retry has to clear the failure as well as try again -- a retry that succeeded while
    /// leaving the error message on screen would show the failure over the open book.
    func testRetryingAfterAFailureOpensTheBook() async throws {
        StubURLProtocol.handler = { _ in .failure(URLError(.cannotConnectToHost)) }
        await model.load()
        XCTAssertNotNil(model.errorMessage)

        try serve("minimal.epub", contentType: "application/epub+zip")
        await model.retry()

        XCTAssertNotNil(model.navigator)
        XCTAssertNil(model.errorMessage)
    }

    // MARK: - Chrome

    /// Visible on arrival, deliberately unlike Android: iOS has no back button, and the
    /// navigator's web view eats horizontal swipes, so the close button has to be on screen when
    /// the reader opens.
    func testTheChromeStartsVisibleAndToggles() {
        XCTAssertTrue(model.isChromeVisible)

        model.toggleChrome()
        XCTAssertFalse(model.isChromeVisible)

        model.toggleChrome()
        XCTAssertTrue(model.isChromeVisible)
    }
}
