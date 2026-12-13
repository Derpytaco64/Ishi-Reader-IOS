import XCTest
import SwiftUI
import ReadiumNavigator
import ReadiumShared
@testable import IshiReader

/// What reaches the navigator. The store is tested next door; this is about the translation from
/// three stored lists into three decoration groups, which is where a highlight either appears on
/// the page or silently does not.
@MainActor
final class AnnotationsControllerTests: XCTestCase {

    /// Records what was pushed, which is the only thing worth asserting about a navigator here --
    /// whether a decoration actually renders is a device question, and no simulator test can
    /// answer it either.
    private final class FakeNavigator: DecorableNavigator {
        var applied: [(group: DecorationGroup, decorations: [Decoration])] = []

        func apply(decorations: [Decoration], in group: DecorationGroup) {
            applied.append((group, decorations))
        }

        func supports(decorationStyle style: Decoration.Style.Id) -> Bool { true }

        func observeDecorationInteractions(
            inGroup group: DecorationGroup,
            onActivated: @escaping OnActivatedCallback
        ) {}

        /// The last list submitted for `group`, which is what the group currently shows.
        func current(_ group: DecorationGroup) -> [Decoration] {
            applied.last { $0.group == group }?.decorations ?? []
        }

        func pushes(to group: DecorationGroup) -> [[Decoration]] {
            applied.filter { $0.group == group }.map(\.decorations)
        }
    }

    private var server: StubAnnotationServer!
    private var database: IshiDatabase!
    private var repository: AnnotationsRepository!
    private var navigator: FakeNavigator!
    private var controller: AnnotationsController!

    private let manifestURL = "http://server:15080/books/one/manifest.json"

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        // A server that remembers. A static stub answering with an empty list would make every
        // test here fail against a *correct* store: a save pushes, the queue clears, and the next
        // read then adopts the server's empty list over what was just written. See
        // `StubAnnotationServer`.
        server = StubAnnotationServer()
        server.install()

        database = try IshiDatabase.inMemory()
        repository = AnnotationsRepository(api: try await makeStubbedAPIClient(), database: database)
        navigator = FakeNavigator()
        controller = AnnotationsController(
            repository: repository,
            manifestURL: manifestURL,
            // Three blinks of 200ms is right on a phone and wrong in a test suite.
            flash: .init(count: 2, on: .milliseconds(1), off: .milliseconds(1)),
            chapterTitleFor: { _ in "Chapter One" }
        )
        await controller.start(navigator: navigator)
    }

    override func tearDown() {
        StubURLProtocol.reset()
        controller = nil
        navigator = nil
        server = nil
        repository = nil
        database = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func locator(_ href: String = "chapter1.xhtml", quote: String = "a sentence") -> Locator {
        Locator(
            href: AnyURL(string: href)!,
            mediaType: .xhtml,
            text: Locator.Text(highlight: quote)
        )
    }

    /// Compared as hex rather than as `UIColor`: two colours built the same way should compare
    /// equal, but `UIColor`'s equality also takes the colour space it was constructed in, and
    /// these come through `UIColor(SwiftUI.Color)`. The hex is what the palette actually promises.
    private func tintHex(of decoration: Decoration) -> String? {
        guard let tint = (decoration.style.config as? Decoration.Style.HighlightConfig)?.tint else {
            return nil
        }
        return Color(uiColor: tint).hexString
    }

    private func hex(_ value: UInt32) -> String {
        String(format: "#%06X", value)
    }

    // MARK: - Groups and tints

    func testEachKindGoesToItsOwnGroupWithItsOwnTint() async throws {
        await controller.addHighlight(at: locator(), color: .blue)
        await controller.addBookmark(at: locator("chapter2.xhtml"))
        await controller.addNote(at: locator("chapter3.xhtml"), text: "a thought")

        let highlights = navigator.current(AnnotationsController.Group.highlights)
        let bookmarks = navigator.current(AnnotationsController.Group.bookmarks)
        let notes = navigator.current(AnnotationsController.Group.notes)

        XCTAssertEqual(highlights.count, 1)
        XCTAssertEqual(bookmarks.count, 1)
        XCTAssertEqual(notes.count, 1)

        XCTAssertEqual(tintHex(of: highlights[0]), hex(HighlightColor.blue.hex))
        XCTAssertEqual(tintHex(of: bookmarks[0]), hex(AnnotationTint.bookmark))
        XCTAssertEqual(tintHex(of: notes[0]), hex(AnnotationTint.note))
    }

    /// A decoration's id is the annotation's own, with no group prefix: an activation event
    /// carries the group name too, so there is nothing to disambiguate.
    func testADecorationCarriesTheAnnotationsOwnID() async throws {
        await controller.addHighlight(at: locator())

        let id = try XCTUnwrap(controller.highlights.first?.id)
        XCTAssertEqual(navigator.current(AnnotationsController.Group.highlights).first?.id, id)
    }

    func testTheQuotedPassageReachesTheDecoration() async throws {
        await controller.addHighlight(at: locator(quote: "the sentence to anchor on"))

        let decoration = try XCTUnwrap(navigator.current(AnnotationsController.Group.highlights).first)
        // What Readium fuzzy-searches the page's text for. Without it a decoration reaches the
        // navigator and then fails to anchor, which looks identical to a rendering fault.
        XCTAssertEqual(decoration.locator.text.highlight, "the sentence to anchor on")
    }

    /// An annotation whose stored locator this toolkit cannot parse is dropped before the
    /// navigator rather than handed over as something unplaceable.
    func testAnUnreadableLocatorIsDroppedRatherThanPushed() async throws {
        // Seeded server-side rather than saved through the client: the point is an annotation
        // this build cannot place, which is a thing another client wrote.
        server.seed(StubAnnotationServer.highlights, .object([
            "id": .string("broken"),
            "color": .string("yellow"),
            "createdAt": .int(1),
            "locator": .string("not a locator"),
        ]))
        await controller.refresh()

        XCTAssertEqual(controller.highlights.count, 1, "it is still in the list and the panel")
        XCTAssertTrue(
            navigator.current(AnnotationsController.Group.highlights).isEmpty,
            "but nothing unplaceable is pushed"
        )
    }

    // MARK: - The diff

    /// `apply(decorations:in:)` diffs against the last list for the group, so an unforced re-push
    /// of an unchanged list does nothing at all. A forced one has to hand over a list the diff
    /// cannot mistake for the one before it -- and it cannot do that by clearing the group first,
    /// because the second call cancels the clear's task before it records the empty baseline. The
    /// generation in `userInfo` is what makes every decoration unequal to the stored copy.
    func testAForcedReapplyPushesAListTheDiffCannotMiss() async throws {
        await controller.addHighlight(at: locator())
        let before = try XCTUnwrap(navigator.current(AnnotationsController.Group.highlights).first)
        navigator.applied.removeAll()

        controller.reapplyDecorations()

        let pushes = navigator.pushes(to: AnnotationsController.Group.highlights)
        XCTAssertEqual(pushes.count, 1, "one push -- a clear first would be cancelled by this one")

        let after = try XCTUnwrap(pushes.first?.first)
        XCTAssertEqual(after.id, before.id, "the same annotation")
        XCTAssertNotEqual(after, before, "but not equal, or the navigator's diff reports nothing")
    }

    /// The other half of the same contract: an ordinary redraw of an unchanged list must *not*
    /// churn, or every page turn would rewrite every decoration on the page.
    func testAnUnforcedReapplyLeavesTheDecorationsEqual() async throws {
        await controller.addHighlight(at: locator())
        let before = try XCTUnwrap(navigator.current(AnnotationsController.Group.highlights).first)

        await controller.refresh()

        let after = try XCTUnwrap(navigator.current(AnnotationsController.Group.highlights).first)
        XCTAssertEqual(after, before)
    }

    // MARK: - Editing

    func testRecolouringKeepsTheSameAnnotation() async throws {
        await controller.addHighlight(at: locator(), color: .yellow)
        let id = try XCTUnwrap(controller.highlights.first?.id)
        let createdAt = try XCTUnwrap(controller.highlights.first?.createdAt)

        await controller.setColor(.purple, forHighlight: id)

        XCTAssertEqual(controller.highlights.count, 1, "a recolour is an edit, not a replacement")
        XCTAssertEqual(controller.highlights.first?.id, id)
        XCTAssertEqual(controller.highlights.first?.color, "purple")
        XCTAssertEqual(controller.highlights.first?.createdAt, createdAt, "and keeps its own timestamp")
        XCTAssertEqual(
            tintHex(of: try XCTUnwrap(navigator.current(AnnotationsController.Group.highlights).first)),
            hex(HighlightColor.purple.hex)
        )
    }

    func testEditingANoteStampsUpdatedAtAndLeavesCreatedAt() async throws {
        await controller.addNote(at: locator(), text: "first")
        let note = try XCTUnwrap(controller.notes.first)
        XCTAssertNil(note.updatedAt, "a new note has never been edited")

        await controller.setText("second", forNote: note.id)

        let edited = try XCTUnwrap(controller.notes.first)
        XCTAssertEqual(edited.text, "second")
        XCTAssertEqual(edited.createdAt, note.createdAt)
        XCTAssertNotNil(edited.updatedAt)
    }

    func testDeletingRemovesItFromTheListAndThePage() async throws {
        await controller.addBookmark(at: locator())
        let id = try XCTUnwrap(controller.bookmarks.first?.id)

        await controller.deleteBookmark(id: id)

        XCTAssertTrue(controller.bookmarks.isEmpty)
        XCTAssertTrue(navigator.current(AnnotationsController.Group.bookmarks).isEmpty)
    }

    func testTheChapterTitleIsResolvedAtCreation() async throws {
        await controller.addHighlight(at: locator())
        XCTAssertEqual(controller.highlights.first?.chapterTitle, "Chapter One")
    }

    // MARK: - The colour card

    func testSelectingAPassageOpensTheCardWithNothingChosen() async throws {
        controller.beginHighlight(at: locator(), frame: CGRect(x: 10, y: 200, width: 180, height: 22))

        let pending = try XCTUnwrap(controller.pendingHighlight)
        XCTAssertFalse(pending.isExisting, "nothing to delete until there is a highlight")
        XCTAssertNil(pending.color, "no swatch is ringed for a passage that is not highlighted yet")
        XCTAssertEqual(pending.frame?.minY, 200, "the card anchors to the selection")
        XCTAssertTrue(controller.highlights.isEmpty, "and nothing is saved until a colour is picked")
    }

    func testChoosingAColourForASelectionCreatesTheHighlight() async throws {
        controller.beginHighlight(at: locator(), frame: nil)
        await controller.chooseColor(.pink)

        XCTAssertEqual(controller.highlights.count, 1)
        XCTAssertEqual(controller.highlights.first?.color, "pink")
        XCTAssertNil(controller.pendingHighlight, "the card closes on the tap")
    }

    func testTappingAnExistingHighlightOpensItsOwnCard() async throws {
        await controller.addHighlight(at: locator(), color: .green)
        let id = try XCTUnwrap(controller.highlights.first?.id)

        controller.showOptions(forHighlight: id, at: CGRect(x: 0, y: 40, width: 100, height: 20))

        let pending = try XCTUnwrap(controller.pendingHighlight)
        XCTAssertTrue(pending.isExisting)
        XCTAssertEqual(pending.color, .green, "its own colour is the one ringed")
    }

    func testChoosingAColourFromAnExistingCardRecolours() async throws {
        await controller.addHighlight(at: locator(), color: .green)
        let id = try XCTUnwrap(controller.highlights.first?.id)

        controller.showOptions(forHighlight: id, at: nil)
        await controller.chooseColor(.blue)

        XCTAssertEqual(controller.highlights.count, 1, "still one highlight")
        XCTAssertEqual(controller.highlights.first?.id, id)
        XCTAssertEqual(controller.highlights.first?.color, "blue")
    }

    func testDeletingFromTheCardRemovesTheHighlight() async throws {
        await controller.addHighlight(at: locator())
        let id = try XCTUnwrap(controller.highlights.first?.id)

        controller.showOptions(forHighlight: id, at: nil)
        await controller.deletePendingHighlight()

        XCTAssertTrue(controller.highlights.isEmpty)
        XCTAssertNil(controller.pendingHighlight)
        XCTAssertTrue(navigator.current(AnnotationsController.Group.highlights).isEmpty)
    }

    func testDismissingTheCardLeavesEverythingAlone() async throws {
        await controller.addHighlight(at: locator(), color: .yellow)
        let id = try XCTUnwrap(controller.highlights.first?.id)

        controller.showOptions(forHighlight: id, at: nil)
        controller.dismissHighlightOptions()

        XCTAssertNil(controller.pendingHighlight)
        XCTAssertEqual(controller.highlights.first?.color, "yellow")
    }

    /// The reader's own items are *added* to the system edit menu rather than replacing it, so
    /// Copy and Look Up survive. What the menu actually looks like is a device question -- a
    /// `UIEditMenuInteraction` is not something a unit test or a snapshot can open -- so this
    /// only holds the arithmetic: the defaults, plus ours.
    func testTheSelectionMenuAddsToTheSystemItemsRatherThanReplacingThem() {
        XCTAssertEqual(
            ReaderSelectionActions.all.count,
            EditingAction.defaultActions.count + 3,
            "Highlight, Note and Bookmark, on top of what iOS already offers"
        )
    }

    // MARK: - The note editor

    func testWritingANoteSavesItAgainstThePassage() async throws {
        controller.beginNote(at: locator(quote: "the sentence"), quote: "the sentence")

        let draft = try XCTUnwrap(controller.noteDraft)
        XCTAssertFalse(draft.isExisting)
        XCTAssertEqual(draft.text, "")
        XCTAssertEqual(draft.quote, "the sentence")

        await controller.saveNoteDraft(text: "a thought about it")

        XCTAssertEqual(controller.notes.count, 1)
        XCTAssertEqual(controller.notes.first?.text, "a thought about it")
        XCTAssertNil(controller.noteDraft)
    }

    func testEditingANoteOpensItsOwnText() async throws {
        await controller.addNote(at: locator(quote: "the sentence"), text: "first thoughts")
        let id = try XCTUnwrap(controller.notes.first?.id)

        controller.editNote(id: id)

        let draft = try XCTUnwrap(controller.noteDraft)
        XCTAssertTrue(draft.isExisting)
        XCTAssertEqual(draft.text, "first thoughts")
        XCTAssertEqual(draft.quote, "the sentence", "and the passage it was written about")
    }

    /// Whitespace is not a note. Saving one would leave a row in the panel that says nothing and
    /// cannot be explained.
    func testSavingABlankNewNoteSavesNothing() async throws {
        controller.beginNote(at: locator())
        await controller.saveNoteDraft(text: "  \u{000A} ")

        XCTAssertTrue(controller.notes.isEmpty)
        XCTAssertNil(controller.noteDraft)
    }

    /// Emptying an existing note deletes it, which is the only sensible reading of "save a note
    /// with nothing in it".
    func testEmptyingAnExistingNoteDeletesIt() async throws {
        await controller.addNote(at: locator(), text: "something")
        let id = try XCTUnwrap(controller.notes.first?.id)

        controller.editNote(id: id)
        await controller.saveNoteDraft(text: "")

        XCTAssertTrue(controller.notes.isEmpty)
        XCTAssertTrue(navigator.current(AnnotationsController.Group.notes).isEmpty)
    }

    func testDismissingADraftLeavesTheNoteAsItWas() async throws {
        await controller.addNote(at: locator(), text: "as written")
        let id = try XCTUnwrap(controller.notes.first?.id)

        controller.editNote(id: id)
        controller.dismissNoteDraft()

        XCTAssertNil(controller.noteDraft)
        XCTAssertEqual(controller.notes.first?.text, "as written")
    }

    func testDeletingFromTheEditorRemovesTheNote() async throws {
        await controller.addNote(at: locator(), text: "a thought")
        let id = try XCTUnwrap(controller.notes.first?.id)

        controller.editNote(id: id)
        await controller.deleteNoteDraft()

        XCTAssertTrue(controller.notes.isEmpty)
        XCTAssertNil(controller.noteDraft)
    }

    // MARK: - The flash

    func testTheFlashBlinksInItsOwnGroupAndClearsUp() async throws {
        // Cleared first: attaching to the navigator already pushed all three real groups, so
        // "the flash touched nothing else" is a claim about what happens from here on.
        navigator.applied.removeAll()

        controller.flashLocator(locator())
        await controller.flashTask?.value

        let pushes = navigator.pushes(to: AnnotationsController.Group.flash)
        // Two blinks: on, off, on, off, and the clear the task leaves behind on its way out.
        XCTAssertEqual(pushes.map(\.count), [1, 0, 1, 0, 0])
        XCTAssertTrue(
            navigator.pushes(to: AnnotationsController.Group.highlights).isEmpty,
            "a blink must never touch the groups the real annotations live in"
        )
    }

    func testASecondFlashCancelsTheFirst() async throws {
        controller.flashLocator(locator())
        let first = controller.flashTask

        controller.flashLocator(locator("chapter2.xhtml"))
        XCTAssertTrue(first?.isCancelled == true, "two blink sequences must not race each other")

        await controller.flashTask?.value
        XCTAssertTrue(navigator.current(AnnotationsController.Group.flash).isEmpty)
    }
}
