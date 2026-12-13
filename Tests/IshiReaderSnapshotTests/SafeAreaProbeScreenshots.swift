import XCTest
import SwiftUI

/// A diagnostic, not a picture of the app.
///
/// The reader's chrome is drawn flush to the top of the frame and overruns the bottom of it, and
/// restructuring `ReaderContent` so that the full-bleed page is a *background* rather than a
/// `ZStack` sibling changed the render by not one pixel. That leaves two candidates and no way to
/// tell them apart by reading the code: either `ignoresSafeArea` inside a background still leaks
/// out to the thing it is behind, or this harness never insets a plain full-screen view in the
/// first place and every non-`NavigationStack` screen has been drawn wrong all along.
///
/// Each probe paints a red bar at the top edge of its content and a blue one at the bottom. On a
/// phone, a probe that respects the safe area puts the red bar at 59pt and the blue one ending at
/// 818pt; one that does not puts them at 0 and 852. Green is the full-bleed layer, where there is
/// one, so anywhere green shows through is area the content declined to take.
///
/// Delete this file once the answer is in the plan.
@MainActor
final class SafeAreaProbeScreenshots: XCTestCase {

    private var bars: some View {
        VStack(spacing: 0) {
            Color.red.frame(height: 8)
            Spacer(minLength: 0)
            Color.blue.frame(height: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The baseline: nothing full-bleed anywhere near it. If this one is flush to the frame, the
    /// harness is the problem and the reader's structure was never at fault.
    func testPlain() throws {
        try ScreenshotHarness.capture(bars, named: "SafeArea-1-Plain", appearances: [.light])
    }

    /// The structure `ReaderContent` now has.
    func testFullBleedBackground() throws {
        try ScreenshotHarness.capture(
            bars.background { Color.green.ignoresSafeArea() },
            named: "SafeArea-2-Background",
            appearances: [.light]
        )
    }

    /// The structure it had before, kept so the two can be compared side by side.
    func testFullBleedSibling() throws {
        try ScreenshotHarness.capture(
            ZStack {
                Color.green.ignoresSafeArea()
                bars
            },
            named: "SafeArea-3-Sibling",
            appearances: [.light]
        )
    }

    /// The explicit form, which asks for the inset rather than relying on the root to supply it.
    /// If this is the only one that lands correctly, it is the fix.
    func testExplicitSafeAreaPadding() throws {
        try ScreenshotHarness.capture(
            bars
                .safeAreaPadding()
                .background { Color.green.ignoresSafeArea() },
            named: "SafeArea-4-Explicit",
            appearances: [.light]
        )
    }
}
