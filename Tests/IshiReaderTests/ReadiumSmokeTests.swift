import XCTest
import ReadiumShared
import ReadiumStreamer
@testable import IshiReader

/// Proves the Readium dependency is real: that it resolves, builds for both the device and the
/// simulator, links into the test host, and actually parses an EPUB.
///
/// Deliberately the whole of Phase 3's first slice. Readium brings nine transitive packages with
/// it and is the largest thing this project will ever depend on; with CI as the only compiler,
/// discovering a resolution or linkage problem *after* a reader screen has been written on top of
/// it would mean unpicking two days of work blind. So the dependency gets its own commit and its
/// own test, and the test opens a real publication rather than merely importing a module -- an
/// `import` that compiles proves nothing about whether the parser works on a runner.
///
/// The fixture is `Tests/Fixtures/minimal.epub`: 1.9 KB, generated rather than downloaded, and
/// valid OCF down to the uncompressed `mimetype` entry coming first in the archive. It carries
/// two chapters and a nav document, which is the least that can distinguish a parsed publication
/// from an empty one.
final class ReadiumSmokeTests: XCTestCase {

    private func openMinimalEPUB() async throws -> Publication {
        let url = try XCTUnwrap(
            FileURL(url: Fixture.directory.appendingPathComponent("minimal.epub")),
            "the fixture path is not a file URL Readium accepts"
        )

        let retriever = AssetRetriever(httpClient: DefaultHTTPClient())
        let asset = try await retriever.retrieve(url: url).get()

        // `EPUBParser` directly rather than `DefaultPublicationParser`, which also wants a
        // `PDFDocumentFactory` for formats this app never opens.
        let opener = PublicationOpener(parser: EPUBParser())
        return try await opener.open(asset: asset, allowUserInteraction: false).get()
    }

    func testAnEPUBParsesIntoAPublication() async throws {
        let publication = try await openMinimalEPUB()

        XCTAssertEqual(publication.metadata.title, "A Minimal Book")
        XCTAssertEqual(publication.metadata.authors.first?.name, "Fixture Author")
    }

    /// The reading order is what the navigator pages through and what a `Locator` points into, so
    /// a publication that parsed but came back with an empty spine would fail later and further
    /// from the cause.
    func testTheSpineComesThroughInOrder() async throws {
        let publication = try await openMinimalEPUB()

        // Asserted by suffix rather than in full: `Link.href` is a URI whose base and encoding
        // are Readium's business, and pinning the exact string here would turn a harmless
        // internal change into a failure that says nothing about this app.
        XCTAssertEqual(publication.readingOrder.count, 2)
        XCTAssertTrue(
            publication.readingOrder.first?.href.hasSuffix("chapter-1.xhtml") ?? false,
            "\(publication.readingOrder.map(\.href))"
        )
        XCTAssertTrue(
            publication.readingOrder.last?.href.hasSuffix("chapter-2.xhtml") ?? false,
            "\(publication.readingOrder.map(\.href))"
        )
    }

    /// Opening a file that is not an EPUB has to fail as a parse error rather than crash or hand
    /// back an empty publication -- the app will be pointed at whatever the server serves.
    func testSomethingThatIsNotAnEPUBIsRejected() async throws {
        let url = try XCTUnwrap(FileURL(url: Fixture.directory.appendingPathComponent("books.json")))

        let retriever = AssetRetriever(httpClient: DefaultHTTPClient())
        guard let asset = try? await retriever.retrieve(url: url).get() else {
            return // The retriever refusing it outright is just as good an answer.
        }

        let opener = PublicationOpener(parser: EPUBParser())
        let result = await opener.open(asset: asset, allowUserInteraction: false)

        switch result {
        case .success:
            XCTFail("a JSON capture parsed as an EPUB publication")
        case .failure:
            break
        }
    }
}
