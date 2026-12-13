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
    /// a plain re-push is silently a no-op. Clearing the group first makes the second call a
    /// genuine list of insertions. Android documents the same thing about the Kotlin side;
    /// verified here against the 3.11.1 sources rather than assumed to port.
    private func apply(force: Bool = false) {
        guard let navigator else { return }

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

        if force {
            navigator.apply(decorations: [], in: Group.highlights)
            navigator.apply(decorations: [], in: Group.notes)
            navigator.apply(decorations: [], in: Group.bookmarks)
        }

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
                style: .highlight(tint: tint(item), isActive: true)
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
