import XCTest
import SwiftUI
import ReadiumShared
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

    // MARK: - The panel

    /// A book with all three kinds in it, in book order. The picture worth having: whether a
    /// highlight row, a bookmark row and a note row can be told apart at a glance, and whether a
    /// two-line excerpt over a quote over a meta line is a row or a wall.
    func testTheAnnotationsPanel() throws {
        try ScreenshotHarness.capture(
            AnnotationsPanel(
                highlights: Fixtures.highlights,
                bookmarks: Fixtures.bookmarks,
                notes: Fixtures.notes,
                isLoading: false,
                totalPositions: 412,
                pageCount: nil,
                onJump: { _ in },
                onDelete: { _ in },
                onEditNote: { _ in },
                onBookmarkThisPage: {}
            )
            .appSettings(AppSettings()),
            named: "Reader-25-AnnotationsPanel",
            devices: [.phone, .phoneSmall]
        )
    }

    /// Writing a note on a passage: empty, with the passage above it so the reader can see what
    /// they are writing about while the sheet covers the book.
    func testTheNoteEditorForANewNote() throws {
        try ScreenshotHarness.capture(
            NoteEditorSheet(
                draft: AnnotationsController.NoteDraft(
                    noteID: nil,
                    locator: Fixtures.readiumLocator,
                    text: "",
                    quote: "the second letter, which he never sent"
                ),
                onSave: { _ in },
                onDelete: nil
            )
            .appSettings(AppSettings()),
            named: "Reader-27-NoteEditor",
            devices: [.phone]
        )
    }

    /// An existing note, which opens editable rather than read-only -- there is no Markdown being
    /// rendered for a view mode to show differently (finding 60) -- and can be deleted from here.
    func testTheNoteEditorForAnExistingNote() throws {
        try ScreenshotHarness.capture(
            NoteEditorSheet(
                draft: AnnotationsController.NoteDraft(
                    noteID: "n1",
                    locator: Fixtures.readiumLocator,
                    text: "This contradicts chapter two -- unless the letter is the one she burned.",
                    quote: "the second letter, which he never sent"
                ),
                onSave: { _ in },
                onDelete: {}
            )
            .appSettings(AppSettings()),
            named: "Reader-28-NoteEditorExisting",
            devices: [.phone]
        )
    }

    /// A book nobody has marked up yet, which is what the panel looks like the first time anyone
    /// opens it.
    func testTheAnnotationsPanelWithNothingInIt() throws {
        try ScreenshotHarness.capture(
            AnnotationsPanel(
                highlights: [],
                bookmarks: [],
                notes: [],
                isLoading: false,
                totalPositions: nil,
                pageCount: nil,
                onJump: { _ in },
                onDelete: { _ in },
                onEditNote: { _ in },
                onBookmarkThisPage: {}
            )
            .appSettings(AppSettings()),
            named: "Reader-26-AnnotationsPanelEmpty",
            devices: [.phone]
        )
    }
}

/// Stored annotations as the server would hand them back.
///
/// `type` on every locator is load-bearing, not padding: `Locator(json:)` requires `href` *and*
/// `type`, and without it every row here would come out unjumpable and with no location label --
/// a picture that looked like a layout bug and was a fixture bug.
private enum Fixtures {

    static func locator(
        href: String,
        position: Int,
        progression: Double,
        quote: String? = nil
    ) -> IshiReader.JSONValue {
        var object: [String: IshiReader.JSONValue] = [
            "href": .string(href),
            "type": .string("application/xhtml+xml"),
            "locations": .object([
                "position": .int(position),
                "progression": .double(progression),
                "totalProgression": .double(progression),
            ]),
        ]
        if let quote { object["text"] = .object(["highlight": .string(quote)]) }
        return .object(object)
    }

    /// For the note editor, which holds a parsed locator rather than a stored one.
    static let readiumLocator = Locator(
        href: AnyURL(string: "OEBPS/chapter-5.xhtml")!,
        mediaType: .xhtml
    )

    static let highlights: [StoredHighlight] = [
        StoredHighlight(
            id: "h1",
            locator: locator(
                href: "OEBPS/chapter-2.xhtml",
                position: 58,
                progression: 0.14,
                quote: "She had the particular stillness of someone who has decided something and not yet said it."
            ),
            color: "yellow",
            createdAt: 1_764_300_000_000,
            chapterTitle: "2. A Complication"
        ),
        StoredHighlight(
            id: "h2",
            locator: locator(
                href: "OEBPS/chapter-4.xhtml",
                position: 170,
                progression: 0.41,
                quote: "Nothing about the house had changed, which was the unsettling part."
            ),
            color: "blue",
            createdAt: 1_764_900_000_000,
            chapterTitle: "4. The Weight of Small Decisions"
        ),
    ]

    static let bookmarks: [StoredBookmark] = [
        // No quote at all, which is what "bookmark this page" produces: the row falls back to its
        // chapter title as its own excerpt and the meta line must then not repeat it.
        StoredBookmark(
            id: "b1",
            locator: locator(href: "OEBPS/chapter-3.xhtml", position: 121, progression: 0.29),
            createdAt: 1_765_000_000_000,
            chapterTitle: "3. An Aside"
        ),
    ]

    static let notes: [StoredNote] = [
        StoredNote(
            id: "n1",
            locator: locator(
                href: "OEBPS/chapter-5.xhtml",
                position: 236,
                progression: 0.57,
                quote: "the second letter, which he never sent"
            ),
            text: "This contradicts chapter two -- unless the letter is the one she burned.",
            createdAt: 1_765_100_000_000,
            updatedAt: 1_765_210_000_000,
            chapterTitle: "5. Correspondence"
        ),
        // Edited never, so the row shows its creation time under "Last edited" -- the one place
        // the two timestamps are interchangeable.
        StoredNote(
            id: "n2",
            locator: locator(href: "OEBPS/chapter-7.xhtml", position: 340, progression: 0.82),
            text: "Check the dates.",
            createdAt: 1_765_300_000_000,
            chapterTitle: "7. The Last Train"
        ),
    ]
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
        // Full-bleed, like the navigator it stands in for. Without this the drawn passage is
        // pushed down by the safe area while the card -- which is anchored in the navigator's own
        // coordinates and ignores it -- is not, so the two disagree by the height of the Dynamic
        // Island and the picture shows a card nowhere near its own passage. That is a fixture
        // fault and it looked exactly like a layout fault.
        ZStack(alignment: .topLeading) {
            colors.background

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
        .ignoresSafeArea()
        .appSettings(AppSettings())
    }
}
