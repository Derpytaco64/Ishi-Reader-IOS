import XCTest
@testable import IshiReader

/// Guards the Info.plist that XcodeGen generates from `project.yml`. A typo in that spec would
/// otherwise only show up as a mysterious runtime failure on a device we cannot debug.
final class AppInfoTests: XCTestCase {
    func testVersionKeysAreSubstituted() {
        // If MARKETING_VERSION / CURRENT_PROJECT_VERSION failed to interpolate, these come through
        // as the literal "$(MARKETING_VERSION)" rather than a number.
        XCTAssertFalse(AppInfo.version.contains("$"), "CFBundleShortVersionString not substituted")
        XCTAssertFalse(AppInfo.build.contains("$"), "CFBundleVersion not substituted")
        XCTAssertNotEqual(AppInfo.version, "?")
        XCTAssertNotEqual(AppInfo.build, "?")
    }

    func testClearTextHTTPIsPermitted() throws {
        // Users point the app at a self-hosted Ishi-Read instance, very often a bare LAN IP with
        // no TLS. Without this the app is unusable, and the failure mode is an opaque -1022.
        let ats = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any],
            "NSAppTransportSecurity missing from Info.plist"
        )
        XCTAssertEqual(ats["NSAllowsArbitraryLoads"] as? Bool, true)
    }

    func testBackgroundAudioIsDeclared() throws {
        // Needed for audiobook playback with the screen locked (Phase 6). An Info.plist key, not a
        // restricted entitlement, so it survives free-Apple-ID signing.
        let modes = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        )
        XCTAssertTrue(modes.contains("audio"))
    }

    func testDeviceIdentifierIsResolved() {
        XCTAssertFalse(AppInfo.deviceIdentifier.isEmpty)
        XCTAssertNotEqual(AppInfo.deviceIdentifier, "unknown")
    }
}
