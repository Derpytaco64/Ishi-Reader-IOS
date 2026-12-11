import XCTest
@testable import IshiReader

/// The server address is typed by hand, by someone who self-hosts and is as likely to enter a
/// bare LAN IP and port as a domain. Getting this wrong is the first thing a new user would hit.
final class ServerURLTests: XCTestCase {

    func testFullURLsPassThrough() throws {
        XCTAssertEqual(
            try ServerURL.normalise("https://ishi.example.test").absoluteString,
            "https://ishi.example.test"
        )
        XCTAssertEqual(
            try ServerURL.normalise("http://192.168.1.23:15080").absoluteString,
            "http://192.168.1.23:15080"
        )
    }

    /// A scheme is the thing people leave out. Defaulting to https rather than rejecting the
    /// input matches the Android client; an instance on plain http needs it typed explicitly.
    func testAMissingSchemeDefaultsToHTTPS() throws {
        XCTAssertEqual(
            try ServerURL.normalise("ishi.example.test").absoluteString,
            "https://ishi.example.test"
        )
        XCTAssertEqual(
            try ServerURL.normalise("192.168.1.23:15080").absoluteString,
            "https://192.168.1.23:15080"
        )
    }

    func testTrailingSlashesAndWhitespaceAreStripped() throws {
        XCTAssertEqual(
            try ServerURL.normalise("  https://ishi.example.test/  ").absoluteString,
            "https://ishi.example.test"
        )
        XCTAssertEqual(
            try ServerURL.normalise("https://ishi.example.test///").absoluteString,
            "https://ishi.example.test"
        )
    }

    /// Some instances sit behind a reverse proxy on a subpath, so the path has to survive.
    func testASubpathIsKept() throws {
        XCTAssertEqual(
            try ServerURL.normalise("https://example.test/ishi/").absoluteString,
            "https://example.test/ishi"
        )
    }

    /// Schemes are case-insensitive, so one spelling is stored -- otherwise "HTTPS://host" and
    /// "https://host" would compare as two different servers and `configure` would rebuild for
    /// what is the same instance.
    func testTheSchemeIsNormalisedToLowercase() throws {
        XCTAssertEqual(
            try ServerURL.normalise("HTTPS://ishi.example.test").absoluteString,
            "https://ishi.example.test"
        )
        XCTAssertEqual(
            try ServerURL.normalise("Http://192.168.1.23:15080").absoluteString,
            "http://192.168.1.23:15080"
        )
    }

    func testRejectsInputWithNoUsableHost() {
        for input in ["", "   ", "/", "https://", "http://"] {
            XCTAssertThrowsError(try ServerURL.normalise(input), "should reject \"\(input)\"") { error in
                guard case APIError.invalidServerURL = error else {
                    return XCTFail("wrong error for \"\(input)\": \(error)")
                }
            }
        }
    }

    /// A non-http scheme is a typo or a paste of something else entirely, and prefixing https
    /// onto it would produce nonsense rather than fail.
    func testRejectsNonHTTPSchemes() {
        for input in ["ftp://example.test", "file:///etc/passwd", "ishi://open"] {
            XCTAssertThrowsError(try ServerURL.normalise(input), "should reject \"\(input)\"")
        }
    }
}
