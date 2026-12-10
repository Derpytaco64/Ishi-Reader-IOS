import XCTest
import SwiftUI
@testable import IshiReader

/// `Color(hex:)` is the shim every ported colour literal will pass through -- the Kotlin source
/// writes colours as `0xFF1B1B1F`, so a byte-order mistake here would silently mis-tint the whole
/// app. Cheap to assert, and with no debugger available it is worth asserting.
final class ThemeTests: XCTestCase {
    func testHexInitialiserMapsChannelsInRGBOrder() throws {
        let components = try XCTUnwrap(UIColor(Color(hex: 0xD4AF37)).cgColor.components)
        XCTAssertEqual(components.count, 4)
        XCTAssertEqual(components[0], 212.0 / 255.0, accuracy: 0.001, "red")
        XCTAssertEqual(components[1], 175.0 / 255.0, accuracy: 0.001, "green")
        XCTAssertEqual(components[2], 55.0 / 255.0, accuracy: 0.001, "blue")
        XCTAssertEqual(components[3], 1.0, accuracy: 0.001, "alpha")
    }

    func testHexInitialiserHonoursOpacity() throws {
        let components = try XCTUnwrap(UIColor(Color(hex: 0x1B1B1F, opacity: 0.5)).cgColor.components)
        XCTAssertEqual(components[3], 0.5, accuracy: 0.001)
    }

    /// The surface colour has to stay `#1B1B1F` to match the Android launcher/splash background.
    func testSurfaceMatchesAndroidSplashBackground() throws {
        let components = try XCTUnwrap(UIColor(IshiTheme.surface).cgColor.components)
        XCTAssertEqual(components[0], 27.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(components[1], 27.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(components[2], 31.0 / 255.0, accuracy: 0.001)
    }
}
