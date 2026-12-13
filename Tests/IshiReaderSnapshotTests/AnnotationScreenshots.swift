import XCTest
import SwiftUI
@testable import IshiReader

/// The colour card, which is the one piece of annotation UI that is not a list.
///
/// Worth capturing for two reasons the code cannot state: five swatches have to be
/// distinguishable from each other at 30 points on a real page colour, and the card has to sit
/// *at* the passage without falling off the screen -- the placement is arithmetic over an anchor
/// rect, and arithmetic that puts a card half off the edge looks fine in a test and wrong in a
/// picture.
@MainActor
final class AnnotationScreenshots: XCTestCase {

    /// A fresh selection: no swatch ringed, nothing to delete, anchored mid-page where there is
    /// room above it.
    func testTheColourCardForANewHighlight() throws {
        try ScreenshotHarness.capture(
            CardOverAPage(
                anchor: CGRect(x: 40, y: 420, width: 260, height: 22),
                selected: nil,
                canDelete: false
            ),
            named: "Reader-23-HighlightCard",
            devices: [.phone, .phoneSmall]
        )
    }

    /// An existing highlight, tapped: its own colour ringed, a delete button, and an anchor close
    /// enough to the top-left corner that the card has to flip below the passage and be pulled
    /// back inside the screen. Both corrections are visible at once, which is the point.
    func testTheColourCardForAnExistingHighlightNearTheEdge() throws {
        try ScreenshotHarness.capture(
            CardOverAPage(
                anchor: CGRect(x: -30, y: 70, width: 120, height: 22),
                selected: .pink,
                canDelete: true
            ),
            named: "Reader-24-HighlightCardExisting",
            devices: [.phone, .phoneSmall]
        )
    }
}

/// The card over something that reads as a page, since the card's whole job is to be legible
/// against one. The lines are drawn rather than typeset: the navigator is a web view and no
/// harness can render it, and what is being checked here is contrast and placement.
private struct CardOverAPage: View {

    let anchor: CGRect
    let selected: HighlightColor?
    let canDelete: Bool

    private var colors: ReaderPageColors {
        ReaderPageColors(settings: ReaderSettings())
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            colors.background
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 11) {
                ForEach(0 ..< 24, id: \.self) { row in
                    Capsule()
                        .fill(colors.foreground.opacity(0.22))
                        .frame(height: 9)
                        .frame(maxWidth: row % 5 == 4 ? 170 : .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 34)
            .padding(.top, 90)

            // The passage the card is about, in the colour it is about to become.
            Capsule()
                .fill((selected ?? .yellow).color)
                .frame(width: max(anchor.width, 40), height: anchor.height)
                .offset(x: max(anchor.minX, 34), y: anchor.minY)

            HighlightColorPopover(
                anchor: anchor,
                selected: selected,
                onSelect: { _ in },
                onDelete: canDelete ? {} : nil,
                onDismiss: {}
            )
        }
        .appSettings(AppSettings())
    }
}
