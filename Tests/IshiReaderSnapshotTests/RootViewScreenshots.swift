import XCTest
import SwiftUI
@testable import IshiReader

/// One screenshot case per screen. Add to this file as each screen lands -- reviewing the uploaded
/// artifact is the "look at it before calling it done" step in PORT_PLAN.md's per-phase
/// verification.
@MainActor
final class RootViewScreenshots: XCTestCase {
    func testRootView() throws {
        try ScreenshotHarness.capture(
            RootView(),
            named: "RootView",
            devices: ScreenshotHarness.Device.allCases
        )
    }
}
