import XCTest
@testable import IshiReader

/// Header parsing for the one route that answers with bytes. These three values decide what a
/// downloaded book is named and whether it is trusted as whole, so each is pinned on its own --
/// `BookDownloadRepositoryTests` covers what the repository then does with them.
final class DownloadedFileTests: XCTestCase {

    // MARK: - Content-Disposition

    func testAQuotedFilenameIsRead() {
        XCTAssertEqual(
            DownloadedFile.parsedFilename(fromDisposition: #"attachment; filename="book.epub""#),
            "book.epub"
        )
    }

    /// Ishi-Read percent-encodes the whole basename, so this is the ordinary case rather than an
    /// edge one: a title with a space in it arrives as `%20` and the extension comes out of the
    /// decoded name.
    func testAPercentEncodedFilenameIsDecoded() {
        XCTAssertEqual(
            DownloadedFile.parsedFilename(
                fromDisposition: #"attachment; filename="A%20Book%2C%20Vol.%201.epub""#
            ),
            "A Book, Vol. 1.epub"
        )
    }

    /// A stray `%` is far likelier to be part of a real title ("100% Perfect Girl") than a broken
    /// encoding, and discarding the name over it would lose the extension with it.
    func testAFilenameThatIsNotValidEncodingIsKeptVerbatim() {
        XCTAssertEqual(
            DownloadedFile.parsedFilename(
                fromDisposition: #"attachment; filename="100% Perfect.epub""#
            ),
            "100% Perfect.epub"
        )
    }

    func testAMissingOrUnquotedFilenameIsNil() {
        XCTAssertNil(DownloadedFile.parsedFilename(fromDisposition: nil))
        XCTAssertNil(DownloadedFile.parsedFilename(fromDisposition: "attachment"))
        XCTAssertNil(
            DownloadedFile.parsedFilename(fromDisposition: "attachment; filename=book.epub")
        )
        XCTAssertNil(DownloadedFile.parsedFilename(fromDisposition: #"attachment; filename="""#))
        // RFC 5987's extended form, which this server never sends -- nil rather than a guess, so
        // the content type decides the extension instead.
        XCTAssertNil(
            DownloadedFile.parsedFilename(fromDisposition: "attachment; filename*=UTF-8''book.epub")
        )
    }

    // MARK: - Content-Type

    func testParametersAreStrippedFromTheMediaType() {
        XCTAssertEqual(
            DownloadedFile.mediaType(from: "application/epub+zip; charset=utf-8"),
            "application/epub+zip"
        )
        XCTAssertEqual(DownloadedFile.mediaType(from: "APPLICATION/PDF"), "application/pdf")
        XCTAssertNil(DownloadedFile.mediaType(from: nil))
        XCTAssertNil(DownloadedFile.mediaType(from: "  "))
    }

    // MARK: - Content-Length

    func testOnlyAWholeNonNegativeLengthIsTrusted() {
        XCTAssertEqual(DownloadedFile.byteCount(from: "1920"), 1920)
        XCTAssertEqual(DownloadedFile.byteCount(from: " 1920 "), 1920)
        XCTAssertEqual(DownloadedFile.byteCount(from: "0"), 0)
        XCTAssertNil(DownloadedFile.byteCount(from: nil))
        XCTAssertNil(DownloadedFile.byteCount(from: ""))
        XCTAssertNil(DownloadedFile.byteCount(from: "1.5"))
        // Nonsense, and trusting it would make every download of this book look truncated for
        // ever -- which, since a truncated download is refused, means the book never opens.
        XCTAssertNil(DownloadedFile.byteCount(from: "-1"))
    }

    // MARK: - From a response

    func testAResponseIsReadIntoAllThreeFields() throws {
        let response = try XCTUnwrap(HTTPURLResponse(
            url: URL(string: "https://ishi.example.test/api/books/download")!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "application/epub+zip",
                "Content-Length": "1920",
                "Content-Disposition": #"attachment; filename="minimal.epub""#,
            ]
        ))

        let file = DownloadedFile(url: URL(fileURLWithPath: "/tmp/body"), response: response)

        XCTAssertEqual(file.filename, "minimal.epub")
        XCTAssertEqual(file.contentType, "application/epub+zip")
        XCTAssertEqual(file.expectedBytes, 1920)
    }

    func testAResponseWithNoHeadersAtAllIsAllNil() throws {
        let response = try XCTUnwrap(HTTPURLResponse(
            url: URL(string: "https://ishi.example.test/api/books/download")!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [:]
        ))

        let file = DownloadedFile(url: URL(fileURLWithPath: "/tmp/body"), response: response)

        XCTAssertNil(file.filename)
        XCTAssertNil(file.contentType)
        XCTAssertNil(file.expectedBytes)
    }
}
