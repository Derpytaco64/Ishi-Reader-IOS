import XCTest
import SwiftUI
import ReadiumShared
@testable import IshiReader

/// The colour card, which is the one piece of annotation UI that is not a list.
///
/// Worth capturing for three reasons the code cannot state: five swatches have to be
/// distinguishable from each other at 30 points on a real page colour; the card has to sit *at*
/// the passage without falling off the screen, which is arithmetic over an anchor rect and
/// arithmetic that puts a card half off the edge looks fine in a test and wrong in a picture; and
/// the fill has to leave the words under it readable, which is a question about type and cannot
/// be asked of a picture with no type in it. Hence ``CardOverAPage`` drawing a page of prose
/// rather than the grey capsules that stood in for one until now.
@MainActor
final class AnnotationScreenshots: XCTestCase {

    /// A fresh selection: no swatch ringed, nothing to delete, and a run that wraps across a line
    /// break -- the usual shape of a highlighted sentence, and the one that puts a rectangle on
    /// two lines at once. Mid-page, so the card sits above the passage uncorrected.
    func testTheColourCardForANewHighlight() throws {
        try ScreenshotHarness.capture(
            CardOverAPage(
                marked: "gazed at one another with brown imperturbable faces",
                selected: nil,
                canDelete: false
            ),
            named: "Reader-23-HighlightCard",
            devices: [.phone, .phoneSmall]
        )
    }

    /// An existing highlight, tapped: its own colour ringed, a delete button, and a run on the
    /// page's first line, which is where both of the card's corrections happen at once. There is
    /// not a card's height above the first line on either phone -- the navigator's own content
    /// inset is 59 points on one and 34 on the other, against a 52-point card and a 12-point
    /// margin -- so it flips below the passage; and a short run against the left margin centres
    /// the card off the left edge, so it is pulled back inside. Both in one picture.
    func testTheColourCardForAnExistingHighlightNearTheEdge() throws {
        try ScreenshotHarness.capture(
            CardOverAPage(
                marked: "North Richmond Street",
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

/// The card over a page of actual prose, because both things being checked here are about type:
/// whether a pastel fill leaves the words under it readable, and whether the fill fits the line it
/// sits on.
///
/// The type is SwiftUI's, not Readium's. The navigator is a web view and this harness gives a view
/// 50ms on a run loop with no network, so the typeset page itself cannot appear in any picture
/// here -- see the note at the top of `ReaderScreenshots`. Drawn type is still the difference
/// between a reviewable picture and an unreviewable one: grey capsules stood here until now, and
/// nothing about a highlight over words could be judged from them. What this is *not* is the real
/// decoration: that is a `background-color` span drawn inside the web view from Readium's own
/// template, and its corner radius and inset are device-only. Only the fill alpha is shared --
/// ``Page/decorationAlpha`` is the figure the navigator is configured with.
private struct CardOverAPage: View {

    /// The words the highlight covers, as they read in ``Page/paragraphs``. Matched word by word
    /// ignoring punctuation, so this can be written the way the sentence runs; a run that crosses
    /// a line break gets a rectangle per line, which is what the web view does with one too.
    let marked: String
    let selected: HighlightColor?
    let canDelete: Bool

    private var colors: ReaderPageColors {
        ReaderPageColors(settings: ReaderSettings())
    }

    var body: some View {
        // Full-bleed, like the navigator it stands in for, and the reason the width is read here:
        // the page wraps to the device it is drawn on. Without the full bleed the drawn page is
        // pushed down by the safe area while the card -- which is anchored in the navigator's own
        // coordinates and ignores it -- is not, so the two disagree by the height of the Dynamic
        // Island and the picture shows a card nowhere near its own passage. That is a fixture
        // fault and it looked exactly like a layout fault.
        GeometryReader { geometry in
            let page = PageTextLayout(marked: marked, width: geometry.size.width)

            ZStack(alignment: .topLeading) {
                colors.background

                ForEach(page.lines) { line in
                    ZStack(alignment: .topLeading) {
                        // Behind the words, sized and placed by the same measurement that wrapped
                        // them, and drawn in the colour the card is about to apply.
                        if let fill = line.marked {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill((selected ?? .yellow).color.opacity(Page.decorationAlpha))
                                .frame(width: fill.width, height: fill.height)
                                .offset(x: fill.minX - Page.margin)
                        }

                        Text(line.text)
                            .font(Font(Page.font))
                            .foregroundStyle(colors.foreground)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .offset(x: Page.margin, y: line.top)
                }

                HighlightColorPopover(
                    anchor: page.anchor,
                    colors: colors,
                    selected: selected,
                    onSelect: { _ in },
                    onDelete: canDelete ? {} : nil,
                    onDismiss: {}
                )
            }
        }
        .ignoresSafeArea()
        .appSettings(AppSettings())
    }
}

/// The stand-in page, wrapped and measured for the width it is being drawn at.
///
/// Wrapped here rather than hand-broken into lines because the two phones are 393 and 375 points
/// wide: lines broken for one overflow the other, and an overflowing line is either drawn off the
/// edge or silently rewrapped -- a fixture fault that looks like a layout fault. Greedy wrapping
/// with the same `UIFont` the text is drawn in, so the rectangle behind the marked words lands on
/// the marked words.
private struct PageTextLayout {

    struct Line: Identifiable {
        let id: Int
        let text: String
        /// Top of this line's box, in the navigator's coordinates.
        let top: CGFloat
        /// The part of this line the highlight covers, in the same coordinates. Nil on every line
        /// the run does not reach.
        let marked: CGRect?
    }

    let lines: [Line]

    /// The union of the marked rectangles: what the navigator hands the popover as a selection
    /// frame, and so what the card places itself against.
    let anchor: CGRect

    init(marked: String, width: CGFloat) {
        let available = width - Page.margin * 2

        // Wrap first, keeping each line's span in the page's own word sequence so the marked run
        // can be located in the wrapped text afterwards.
        var words: [String] = []
        var wrapped: [(text: String, span: Range<Int>, top: CGFloat)] = []
        var y = Page.firstLineTop(width: width)

        for (index, paragraph) in Page.paragraphs.enumerated() {
            if index > 0 { y += Page.paragraphGap }
            var current: [String] = []
            var start = words.count

            func flush() {
                guard !current.isEmpty else { return }
                wrapped.append((current.joined(separator: " "), start ..< words.count, y))
                y += Page.lineHeight
                current = []
                start = words.count
            }

            for word in paragraph.split(separator: " ").map(String.init) {
                if !current.isEmpty, Page.width(of: (current + [word]).joined(separator: " ")) > available {
                    flush()
                }
                current.append(word)
                words.append(word)
            }
            flush()
        }

        let needle = marked.split(separator: " ").map { Page.key(String($0)) }
        guard
            let first = words.indices.first(where: { index in
                index + needle.count <= words.count
                    && words[index ..< index + needle.count].map(Page.key) == needle
            })
        else {
            // Loudly, like the rest of this harness: a run that is not in the text would otherwise
            // produce a page with no highlight on it and a card pointing at nothing.
            preconditionFailure("the run \"\(marked)\" is not in the stand-in page's text")
        }
        let run = first ..< (first + needle.count)

        var fills: [CGRect] = []
        lines = wrapped.enumerated().map { index, line in
            let lower = max(line.span.lowerBound, run.lowerBound)
            let upper = min(line.span.upperBound, run.upperBound)
            guard lower < upper else {
                return Line(id: index, text: line.text, top: line.top, marked: nil)
            }

            let before = words[line.span.lowerBound ..< lower]
            let fill = CGRect(
                x: Page.margin + (before.isEmpty ? 0 : Page.width(of: before.joined(separator: " ") + " ")),
                y: line.top,
                width: Page.width(of: words[lower ..< upper].joined(separator: " ")),
                // The text's own box, which is what a background colour on a span covers -- not
                // the line box, which is taller by the leading.
                height: Page.font.lineHeight
            )
            fills.append(fill)
            return Line(id: index, text: line.text, top: line.top, marked: fill)
        }

        anchor = fills.dropFirst().reduce(fills[0]) { $0.union($1) }
    }
}

/// The stand-in page's type and text.
private enum Page {

    /// Serif at body size. Readium renders reflowable text at the web view's own default size
    /// scaled by ``ReaderSettings/fontSize``, which is 1.0 here, in the publisher's family or the
    /// reader's -- and serif at around 17 points is what that comes to with the defaults this app
    /// ships. Fixed rather than Dynamic Type, so the measurement below and the drawing agree.
    static let font: UIFont = {
        let base = UIFont.systemFont(ofSize: fontSize)
        guard let serif = base.fontDescriptor.withDesign(.serif) else { return base }
        return UIFont(descriptor: serif, size: fontSize)
    }()

    static let fontSize: CGFloat = 17

    /// ``ReaderLineHeight/normal``, applied the way CSS applies it: a multiple of the font size,
    /// not of the font's own line height.
    static let lineHeight = fontSize * CGFloat(ReaderLineHeight.normal.value)

    static let paragraphGap: CGFloat = 10
    static let margin: CGFloat = 24

    /// What the navigator fills a tinted decoration at.
    ///
    /// Android's figure, set there because `HtmlDecorationTemplate` overrides whatever alpha the
    /// tint itself carries, and matched on this side so the five colours mean the same thing on
    /// both clients -- see `ReaderViewModel.build(for:at:)`.
    static let decorationAlpha = 0.45

    /// Where the first line of a page sits, in the navigator's own coordinates.
    ///
    /// `ReaderViewModel.contentInsets` asks for 34 points at the compact size class and the
    /// navigator takes `max(windowSafeArea, configured)`, so the answer is per device: 59 points
    /// on a phone with a Dynamic Island, 34 on one with a home button. Looked up from the
    /// harness's own device table rather than fixed, because a selection on the first line is the
    /// case the card has to flip below, and whether it flips depends on this number.
    static func firstLineTop(width: CGFloat) -> CGFloat {
        let device = ScreenshotHarness.Device.allCases.first { $0.size.width == width }
        return max(device?.safeAreaInsets.top ?? 0, 34)
    }

    static func width(of text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// A word reduced to what it is for matching: punctuation at either end is not part of the run
    /// anyone selected, so a marked run can be written the way the sentence reads.
    static func key(_ word: String) -> String {
        word.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).lowercased()
    }

    /// The opening of Joyce's "Araby", which is in the public domain and is the book the migration
    /// fixtures use too. Real sentences rather than lorem ipsum: the question these pictures
    /// answer is whether words stay readable under a fill, and invented words with the wrong
    /// letter frequencies answer it badly.
    static let paragraphs = [
        """
        North Richmond Street, being blind, was a quiet street except in the hour when the \
        Christian Brothers' School set the boys free. An uninhabited house of two storeys stood at \
        the blind end, detached from its neighbours in a square ground.
        """,
        """
        The other houses of the street, conscious of decent lives within them, gazed at one \
        another with brown imperturbable faces. The former tenant of our house, a priest, had died \
        in the back drawing-room.
        """,
        """
        Air, musty from having been long enclosed, hung in all the rooms, and the waste room \
        behind the kitchen was littered with old useless papers.
        """,
        """
        Among these I found a few paper-covered books, the pages of which were curled and damp. I \
        liked the last best because its leaves were yellow.
        """,
        """
        The wild garden behind the house contained a central apple-tree and a few straggling \
        bushes, under one of which I found the late tenant's rusty bicycle-pump.
        """,
    ]
}
