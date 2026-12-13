import Foundation
import Observation
import ReadiumNavigator
import ReadiumShared
import UIKit

/// One open book's highlights, bookmarks and notes, and the decorations that draw them on the
/// page.
///
/// Separate from `ReaderViewModel` rather than folded into it, mirroring Android's split: that
/// model is already the largest file in the project and this is a self-contained concern with its
/// own repository, its own three lists and its own relationship with the navigator. The reader
/// owns one of these and hands it the navigator once the book is open.
@MainActor
@Observable
public final class AnnotationsController {

    /// Group names. One per feature, as the toolkit's own documentation asks for, and the flash
    /// gets one of its own so its blinking can never interfere with the diff the real groups are
    /// subject to -- see ``apply(force:)``.
    enum Group {
        static let highlights: DecorationGroup = "highlights"
        static let notes: DecorationGroup = "notes"
        static let bookmarks: DecorationGroup = "bookmarks"
        static let flash: DecorationGroup = "flash"
    }

    /// How the post-jump flash blinks. Android's numbers; parameters rather than constants only so
    /// a test does not have to wait a second for three real blinks.
    public struct Flash: Sendable {
        public var count: Int
        public var on: Duration
        public var off: Duration

        public init(count: Int = 3, on: Duration = .milliseconds(200), off: Duration = .milliseconds(120)) {
            self.count = count
            self.on = on
            self.off = off
        }
    }

    /// A highlight waiting on a colour: either a passage the reader has just selected, or an
    /// existing highlight they tapped.
    ///
    /// One type for both, because the card is the same card -- the website's `SelectionPopover`
    /// makes the same choice, branching only on whether there is something to delete.
    public struct PendingHighlight: Identifiable, Equatable {
        /// Nil for a selection that is not a highlight yet.
        public let highlightID: String?
        public let locator: Locator
        /// Where the selection or the tapped decoration sits in the navigator's own coordinates,
        /// for anchoring the card to it. Nil means centre it.
        public let frame: CGRect?
        /// Drawn as a ring on the current swatch. The website relies on `:hover` for this, which
        /// does not exist on a touch screen.
        public let color: HighlightColor?

        public var id: String { highlightID ?? "new" }
        public var isExisting: Bool { highlightID != nil }
    }

    public private(set) var pendingHighlight: PendingHighlight?

    /// A note being written or edited.
    ///
    /// One type for both again: the editor is the same editor, and `noteID` is what says whether
    /// there is something to delete.
    public struct NoteDraft: Identifiable, Equatable {
        public let noteID: String?
        public let locator: Locator
        /// What the note says now. Empty for a new one.
        public let text: String
        /// The passage it is attached to, when it was made from a selection.
        public let quote: String?

        public var id: String { noteID ?? "new" }
        public var isExisting: Bool { noteID != nil }
    }

    public private(set) var noteDraft: NoteDraft?

    public private(set) var isLoading = true
    public private(set) var highlights: [StoredHighlight] = []
    public private(set) var bookmarks: [StoredBookmark] = []
    public private(set) var notes: [StoredNote] = []

    private let repository: AnnotationsRepository
    private let manifestURL: String
    private let flash: Flash

    /// Resolves a locator to the chapter it falls in. Readium's own `Locator.title` is frequently
    /// blank -- the website's manifest often carries no title on a locator at all -- so the
    /// reader's own index is asked first and `title` is only the fallback.
    private let chapterTitleFor: @MainActor (Locator) -> String?

    /// Held strongly, which is safe here and worth saying why: the navigator does not own this
    /// controller, and the one reference back -- a decoration-interaction callback -- captures
    /// `self` weakly. `DecorableNavigator` is not class-bound, so `weak` is not available anyway.
    private var navigator: (any DecorableNavigator)?

    /// Internal rather than private only so a test can await a blink sequence instead of
    /// sleeping and hoping. Nothing else should touch it.
    private(set) var flashTask: Task<Void, Never>?

    /// Bumped by a forced re-apply, and carried in every decoration's `userInfo` so the
    /// navigator's diff cannot mistake the new list for the old one. See ``apply(force:)``.
    private var generation = 0

    public init(
        repository: AnnotationsRepository,
        manifestURL: String,
        flash: Flash = Flash(),
        chapterTitleFor: @escaping @MainActor (Locator) -> String? = { _ in nil }
    ) {
        self.repository = repository
        self.manifestURL = manifestURL
        self.flash = flash
        self.chapterTitleFor = chapterTitleFor
    }

    // MARK: - Lifecycle

    /// Attaches to a navigator and loads the book's annotations onto it.
    public func start(navigator: any DecorableNavigator) async {
        self.navigator = navigator

        // Tapping a highlight reopens the same card the selection does, on its own decoration's
        // rect. The event carries the group, so the decoration's id needs no prefix to say which
        // of the three lists it came from.
        //
        // Hopped onto the main actor rather than assumed to be on it: the toolkit documents
        // nothing about which context a decoration callback arrives on, and opening a card one
        // turn later is not something a reader can perceive.
        navigator.observeDecorationInteractions(inGroup: Group.highlights) { [weak self] event in
            let id = event.decoration.id
            let rect = event.rect
            Task { @MainActor in
                self?.showOptions(forHighlight: id, at: rect)
            }
        }

        // Tapping a note on the page opens the note, which is the only way to read one without
        // going through the panel.
        navigator.observeDecorationInteractions(inGroup: Group.notes) { [weak self] event in
            let id = event.decoration.id
            Task { @MainActor in
                self?.editNote(id: id)
            }
        }

        isLoading = true
        await refresh()
    }

    /// Re-reads all three lists and redraws them.
    ///
    /// Three sequential reads rather than three concurrent ones: they share one actor and one
    /// SQLite connection, so a `withTaskGroup` would queue on the same lock and buy nothing but a
    /// harder failure mode.
    public func refresh() async {
        highlights = await repository.all(StoredHighlight.self, manifestURL: manifestURL)
        bookmarks = await repository.all(StoredBookmark.self, manifestURL: manifestURL)
        notes = await repository.all(StoredNote.self, manifestURL: manifestURL)
        isLoading = false
        apply()
    }

    /// Redraws the current lists without re-reading them -- for the reader to call when the
    /// visible chapter changes, as a defence against decorations that raced the first load.
    ///
    /// Forced, because an unforced re-push of an unchanged list does nothing at all.
    public func reapplyDecorations() {
        apply(force: true)
    }

    // MARK: - Decorations

    /// Pushes the three groups to the navigator.
    ///
    /// **`force` exists because `apply(decorations:in:)` is a diff, not a draw.** The toolkit
    /// keeps the last list submitted for each group and runs `DiffableDecoration.changesByHREF`
    /// against it, so handing it an identical list produces zero changes and zero JavaScript --
    /// a plain re-push is silently a no-op, exactly as on Android.
    ///
    /// **Android's fix for that does not port, and the reason is mechanical.** There, the group
    /// is cleared first and the second call is then a list of insertions. Here,
    /// `apply(decorations:in:)` *cancels the group's pending task* before starting a new one, and
    /// the task is what writes the group's new baseline. So a clear immediately followed by an
    /// apply is cancelled before it records the empty list, the second call diffs against the
    /// original one after all, and the re-push is the no-op it was meant not to be.
    ///
    /// So force bumps a generation counter carried in each decoration's `userInfo` instead. That
    /// makes every decoration unequal to the copy the navigator is holding, which the diff reports
    /// as an update for each -- and `update()` in the decorator script is `remove()` then `add()`,
    /// so it builds the DOM range a re-push exists to build. `userInfo` is documented as "context
    /// data specific to a reading app. Readium does not use it", and `Decoration.jsonObject`
    /// serialises only id, locator and style, so none of this reaches the page: it is a diff
    /// trigger and nothing else. All of it read off the 3.11.1 sources.
    private func apply(force: Bool = false) {
        guard let navigator else { return }
        if force { generation += 1 }

        let highlightDecorations = decorations(
            for: highlights,
            locator: \.locator,
            tint: { HighlightColor(id: $0.color).uiColor }
        )
        let noteDecorations = decorations(
            for: notes,
            locator: \.locator,
            tint: { _ in AnnotationTint.uiColor(AnnotationTint.note) }
        )
        let bookmarkDecorations = decorations(
            for: bookmarks,
            locator: \.locator,
            tint: { _ in AnnotationTint.uiColor(AnnotationTint.bookmark) }
        )

        logSkipped(
            highlights: highlightDecorations.count,
            notes: noteDecorations.count,
            bookmarks: bookmarkDecorations.count
        )

        navigator.apply(decorations: highlightDecorations, in: Group.highlights)
        navigator.apply(decorations: noteDecorations, in: Group.notes)
        navigator.apply(decorations: bookmarkDecorations, in: Group.bookmarks)
    }

    /// A decoration per item whose stored locator this copy of the toolkit can read. One it
    /// cannot is dropped here, which is why the count is logged: an annotation listed in the panel
    /// but invisible in the text looks exactly like a rendering fault.
    private func decorations<Item: AnnotationItem>(
        for items: [Item],
        locator: KeyPath<Item, JSONValue?>,
        tint: (Item) -> UIColor
    ) -> [Decoration] {
        items.compactMap { item in
            guard
                let value = item[keyPath: locator],
                let locator = LocatorBridge.locator(from: value)
            else { return nil }

            return Decoration(
                id: item.id,
                locator: locator,
                style: .highlight(tint: tint(item), isActive: true),
                userInfo: ["generation": generation]
            )
        }
    }

    private func logSkipped(highlights: Int, notes: Int, bookmarks: Int) {
        let skipped = (self.highlights.count - highlights)
            + (self.notes.count - notes)
            + (self.bookmarks.count - bookmarks)
        guard skipped > 0 else { return }
        // Public: it names no content, only how many annotations this build could not place.
        Log.reader.info("\(skipped, privacy: .public) annotation(s) have a locator this build cannot read")
    }

    /// Blinks a decoration at `locator` a few times.
    ///
    /// The feedback that a jump landed. Without it, a jump to an annotation that happens to sit
    /// where the reader already was is indistinguishable from one that silently did nothing. Any
    /// flash already running is cancelled, so jumping twice quickly does not leave two blink
    /// sequences fighting over one group.
    public func flashLocator(_ locator: Locator) {
        guard let navigator else { return }
        flashTask?.cancel()

        let decoration = Decoration(
            id: "flash",
            locator: locator,
            style: .highlight(tint: AnnotationTint.uiColor(AnnotationTint.flash), isActive: true)
        )

        flashTask = Task { [flash] in
            defer { navigator.apply(decorations: [], in: Group.flash) }
            for _ in 0 ..< flash.count {
                navigator.apply(decorations: [decoration], in: Group.flash)
                guard (try? await Task.sleep(for: flash.on)) != nil else { return }
                navigator.apply(decorations: [], in: Group.flash)
                guard (try? await Task.sleep(for: flash.off)) != nil else { return }
            }
        }
    }

    // MARK: - Lookups

    public func highlight(id: String) -> StoredHighlight? { highlights.first { $0.id == id } }
    public func bookmark(id: String) -> StoredBookmark? { bookmarks.first { $0.id == id } }
    public func note(id: String) -> StoredNote? { notes.first { $0.id == id } }

    // MARK: - Highlights

    /// Opens the colour card for a passage the reader has selected but not yet highlighted.
    ///
    /// Takes the locator and the rect rather than the `Selection` they came out of, which keeps
    /// this testable: `Selection`'s memberwise initialiser is internal to the toolkit, so a test
    /// in this project cannot build one at all.
    public func beginHighlight(at locator: Locator, frame: CGRect?) {
        pendingHighlight = PendingHighlight(
            highlightID: nil,
            locator: locator,
            frame: frame,
            color: nil
        )
    }

    /// Opens the same card for an existing highlight, with its colour ringed and a delete button.
    public func showOptions(forHighlight id: String, at frame: CGRect?) {
        guard
            let existing = highlight(id: id),
            let value = existing.locator,
            let locator = LocatorBridge.locator(from: value)
        else { return }

        pendingHighlight = PendingHighlight(
            highlightID: id,
            locator: locator,
            frame: frame,
            color: HighlightColor(id: existing.color)
        )
    }

    public func dismissHighlightOptions() {
        pendingHighlight = nil
    }

    /// Creates the pending highlight, or recolours the existing one.
    public func chooseColor(_ color: HighlightColor) async {
        guard let pending = pendingHighlight else { return }
        // Closed first, so the card goes away on the tap rather than when the write comes back.
        pendingHighlight = nil

        if let id = pending.highlightID {
            await setColor(color, forHighlight: id)
        } else {
            await addHighlight(at: pending.locator, color: color)
        }
    }

    public func deletePendingHighlight() async {
        guard let id = pendingHighlight?.highlightID else { return }
        pendingHighlight = nil
        await deleteHighlight(id: id)
    }

    public func addHighlight(at locator: Locator, color: HighlightColor = .fallback) async {
        guard let json = LocatorBridge.json(from: locator) else { return }
        let item = StoredHighlight(
            id: Self.newID(),
            locator: json,
            color: color.rawValue,
            createdAt: Self.now(),
            chapterTitle: chapterTitle(for: locator)
        )
        await repository.save(item, manifestURL: manifestURL)
        await refresh()
    }

    /// Upsert-by-id is the only write there is, so recolouring is a re-save and never a
    /// delete-then-create -- which would lose the item's id, and with it anything the website or
    /// Android has stored against it.
    public func setColor(_ color: HighlightColor, forHighlight id: String) async {
        guard let existing = highlight(id: id) else { return }
        let updated = StoredHighlight(
            id: existing.id,
            locator: existing.locator,
            color: color.rawValue,
            createdAt: existing.createdAt,
            chapterTitle: existing.chapterTitle
        )
        await repository.save(updated, manifestURL: manifestURL)
        await refresh()
    }

    public func deleteHighlight(id: String) async {
        await repository.delete(StoredHighlight.self, id: id, manifestURL: manifestURL)
        await refresh()
    }

    // MARK: - Bookmarks

    public func addBookmark(at locator: Locator) async {
        guard let json = LocatorBridge.json(from: locator) else { return }
        let item = StoredBookmark(
            id: Self.newID(),
            locator: json,
            createdAt: Self.now(),
            chapterTitle: chapterTitle(for: locator)
        )
        await repository.save(item, manifestURL: manifestURL)
        await refresh()
    }

    public func deleteBookmark(id: String) async {
        await repository.delete(StoredBookmark.self, id: id, manifestURL: manifestURL)
        await refresh()
    }

    // MARK: - Notes

    /// Opens an empty editor for a passage the reader selected.
    public func beginNote(at locator: Locator, quote: String? = nil) {
        noteDraft = NoteDraft(noteID: nil, locator: locator, text: "", quote: quote)
    }

    /// Opens an existing note for editing, from a panel row or from its own decoration.
    public func editNote(id: String) {
        guard
            let existing = note(id: id),
            let value = existing.locator,
            let locator = LocatorBridge.locator(from: value)
        else { return }

        noteDraft = NoteDraft(
            noteID: id,
            locator: locator,
            text: existing.text,
            quote: existing.highlightedText
        )
    }

    public func dismissNoteDraft() {
        noteDraft = nil
    }

    /// Saves the draft: a new note, or an edit of the one being held.
    ///
    /// An empty note is not saved at all, and an existing one emptied is deleted rather than left
    /// as a blank row nothing can explain.
    public func saveNoteDraft(text: String) async {
        guard let draft = noteDraft else { return }
        noteDraft = nil

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            if let id = draft.noteID { await deleteNote(id: id) }
            return
        }

        if let id = draft.noteID {
            await setText(trimmed, forNote: id)
        } else {
            await addNote(at: draft.locator, text: trimmed)
        }
    }

    public func deleteNoteDraft() async {
        guard let id = noteDraft?.noteID else { return }
        noteDraft = nil
        await deleteNote(id: id)
    }

    public func addNote(at locator: Locator, text: String) async {
        guard let json = LocatorBridge.json(from: locator) else { return }
        let item = StoredNote(
            id: Self.newID(),
            locator: json,
            text: text,
            createdAt: Self.now(),
            chapterTitle: chapterTitle(for: locator)
        )
        await repository.save(item, manifestURL: manifestURL)
        await refresh()
    }

    /// Editing is the same POST as creating, with a fresh `updatedAt`. `createdAt` is left exactly
    /// as it was, fractional milliseconds and all -- it is not this client's to round.
    public func setText(_ text: String, forNote id: String) async {
        guard let existing = note(id: id) else { return }
        let updated = StoredNote(
            id: existing.id,
            locator: existing.locator,
            text: text,
            createdAt: existing.createdAt,
            updatedAt: Self.now(),
            chapterTitle: existing.chapterTitle
        )
        await repository.save(updated, manifestURL: manifestURL)
        await refresh()
    }

    public func deleteNote(id: String) async {
        await repository.delete(StoredNote.self, id: id, manifestURL: manifestURL)
        await refresh()
    }

    /// Deletes whatever a panel row stands for. The row knows which of the three lists it came
    /// from, so the panel does not have to.
    public func delete(_ row: AnnotationRow) async {
        switch row.kind {
        case .highlight: await deleteHighlight(id: row.id)
        case .bookmark: await deleteBookmark(id: row.id)
        case .note: await deleteNote(id: row.id)
        }
    }

    // MARK: - Internals

    private func chapterTitle(for locator: Locator) -> String? {
        chapterTitleFor(locator) ?? locator.title
    }

    /// Lowercased, which `UUID.uuidString` is not. Nothing reads these -- the server treats an id
    /// as opaque -- but every id the website and Android have written is lowercase, and a list
    /// that is half one and half the other is harder to read in a database than it needs to be.
    private static func newID() -> String {
        UUID().uuidString.lowercased()
    }

    /// Whole epoch milliseconds, as both other clients write. Reading tolerates the fractional
    /// values the website has already stored; writing does not need to produce them.
    private static func now() -> Double {
        (Date().timeIntervalSince1970 * 1000).rounded()
    }
}
