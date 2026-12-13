import Foundation
import Observation

/// One book's own screen.
///
/// **Scope note.** The Android original also shows a reading-timer snapshot (time read, pace,
/// time left), this book's completed-read history and AniList tracking. Those read from
/// repositories that arrive in Phase 8, so the sections are added where their data is. The
/// annotations section arrived with Phase 4 and is here. What is here is complete, not stubbed.
@MainActor
@Observable
public final class BookDetailViewModel {

    public let book: Book

    /// 0...100, one decimal place, matching the website's rounding. Nil means no progress yet, in
    /// which case the dial is hidden rather than drawn at zero.
    public private(set) var percentRead: Double?
    public private(set) var isLoading = false

    /// This book's annotations, for the section at the bottom of the screen.
    public private(set) var highlights: [StoredHighlight] = []
    public private(set) var bookmarks: [StoredBookmark] = []
    public private(set) var notes: [StoredNote] = []

    /// A note opened for editing from a row here, driving the same editor the reader uses.
    public private(set) var noteDraft: AnnotationsController.NoteDraft?

    private var baseURL: URL?
    private let positions: PositionRepository
    private let annotations: AnnotationsRepository
    private let api: APIClient

    public init(
        book: Book,
        positions: PositionRepository,
        annotations: AnnotationsRepository,
        api: APIClient
    ) {
        self.book = book
        self.positions = positions
        self.annotations = annotations
        self.api = api
    }

    /// Re-read on every appearance, not just the first.
    ///
    /// `position` reconciles against the server before answering, so this picks up a position set
    /// on the website or another device -- and, once the reader exists, whatever was just read.
    public func refresh() async {
        baseURL = await api.baseURL
        isLoading = percentRead == nil
        defer { isLoading = false }

        let manifestURL = book.manifestURL
        let locator = await positions.position(manifestURL: manifestURL)
        // The reconcile above has already written whatever it adopted, so the local percent
        // reflects the same save this locator came from. It falls back to recomputing from the
        // locator only for a row saved before the exact-percent cache existed, or a locator
        // adopted fresh from the server in this very call.
        percentRead = await positions.localPercent(manifestURL: manifestURL)
            ?? percentFromLocator(locator)

        await refreshAnnotations()
    }

    /// Fetches the three lists, which also pushes anything this device still has queued for this
    /// book -- so a highlight made offline settles when its book's screen is opened, not only
    /// when its reader is.
    public func refreshAnnotations() async {
        highlights = await annotations.all(StoredHighlight.self, manifestURL: book.manifestURL)
        bookmarks = await annotations.all(StoredBookmark.self, manifestURL: book.manifestURL)
        notes = await annotations.all(StoredNote.self, manifestURL: book.manifestURL)
    }

    public func delete(_ row: AnnotationRow) async {
        switch row.kind {
        case .highlight:
            await annotations.delete(StoredHighlight.self, id: row.id, manifestURL: book.manifestURL)
        case .bookmark:
            await annotations.delete(StoredBookmark.self, id: row.id, manifestURL: book.manifestURL)
        case .note:
            await annotations.delete(StoredNote.self, id: row.id, manifestURL: book.manifestURL)
        }
        await refreshAnnotations()
    }

    // MARK: - Editing a note from here

    public func editNote(_ row: AnnotationRow) {
        guard row.kind == .note, let locator = row.locator else { return }
        noteDraft = AnnotationsController.NoteDraft(
            noteID: row.id,
            locator: locator,
            text: row.noteText ?? "",
            quote: row.quote
        )
    }

    public func dismissNoteDraft() {
        noteDraft = nil
    }

    /// The same rules as the reader's editor: an emptied note is deleted rather than left as a
    /// blank row. See `AnnotationsController.saveNoteDraft`.
    public func saveNoteDraft(text: String) async {
        guard let draft = noteDraft, let id = draft.noteID, let existing = notes.first(where: { $0.id == id })
        else {
            noteDraft = nil
            return
        }
        noteDraft = nil

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            await annotations.delete(StoredNote.self, id: id, manifestURL: book.manifestURL)
        } else {
            await annotations.save(
                StoredNote(
                    id: existing.id,
                    locator: existing.locator,
                    text: trimmed,
                    createdAt: existing.createdAt,
                    updatedAt: (Date().timeIntervalSince1970 * 1000).rounded(),
                    chapterTitle: existing.chapterTitle
                ),
                manifestURL: book.manifestURL
            )
        }
        await refreshAnnotations()
    }

    // MARK: - Export

    /// This book's annotations as a Markdown document, for the share sheet.
    public var annotationsDocument: AnnotationsDocument {
        AnnotationsDocument(
            filename: AnnotationsMarkdown.filename(for: book.title),
            markdown: AnnotationsMarkdown.document(
                title: book.title,
                author: book.author,
                notes: notes,
                highlights: highlights,
                bookmarks: bookmarks
            )
        )
    }

    public var hasAnnotations: Bool {
        !(highlights.isEmpty && bookmarks.isEmpty && notes.isEmpty)
    }

    // MARK: - Presentation

    public var coverURL: URL? {
        guard let baseURL, !book.cover.isEmpty else { return nil }
        let suffix = book.cover.hasPrefix("/") ? String(book.cover.dropFirst()) : book.cover
        return URL(string: baseURL.absoluteString + "/" + suffix)
    }

    /// "Series Name #3", or just the name for a volume with no position.
    public var seriesLabel: String? {
        guard let series = book.series else { return nil }
        guard let position = series.position else { return series.name }
        return "\(series.name) #\(formatPosition(position))"
    }

    /// A whole-numbered volume reads as "#3", not "#3.0"; a half-volume side story keeps its
    /// decimal. The server stores both as a `Double`.
    private func formatPosition(_ position: Double) -> String {
        position == position.rounded() && abs(position) < 1e9
            ? String(Int(position))
            : String(format: "%g", position)
    }

    /// The pill row under the primary action: facts about the file rather than about the reading.
    ///
    /// Android includes a page count here, which comes from `/api/userdata/pageCount` and can
    /// trigger an expensive server-side sweep on a cache miss; that chip arrives with the reading
    /// statistics in Phase 8.
    public var metadataChips: [String] {
        var chips: [String] = []
        if let addedAt = book.addedAt {
            chips.append("Added: \(Self.dateFormatter.string(from: Millis.date(Int64(addedAt))))")
        }
        if let modified = book.modified, let text = Self.manifestDate(modified) {
            chips.append("Last modified: \(text)")
        }
        if let published = book.published, let text = Self.manifestDate(published) {
            chips.append("Published: \(text)")
        }
        if let publisher = book.publisher, !publisher.isEmpty { chips.append("Publisher: \(publisher)") }
        if let fileSize = book.fileSize, !fileSize.isEmpty { chips.append("Size: \(fileSize)") }
        // Only ever set for audiobooks, and zero is a real but uninformative answer -- dropped the
        // same way the website's own truthiness check drops it.
        if let duration = book.duration, duration > 0 {
            chips.append("Length: \(formatDuration(duration))")
        }
        return chips
    }

    /// Exact, not estimated: an audiobook's remaining time comes from the track's own duration and
    /// the position, with no words-per-minute guess in it.
    public var timeRemaining: String? {
        guard book.isAudiobook,
              let duration = book.duration, duration > 0,
              let percentRead
        else { return nil }
        return formatDuration(max(0, duration * (1 - percentRead / 100)))
    }

    public var primaryActionTitle: String { book.isAudiobook ? "Play" : "Read" }

    /// `addedAt` is epoch milliseconds -- a real instant, so it reads in the device's own
    /// timezone, unlike the manifest dates below.
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    /// `modified` and `published` arrive as manifest strings, and the website renders both in the
    /// same calibre-style "May 20, 2019" -- so showing them raw here made one screen disagree with
    /// the other about the same book, and put three date formats in one chip row.
    ///
    /// Two details ported along with the format, both from `StatefulBookSheet.formatDate`:
    ///
    /// - **UTC, not local.** A date-only value is serialized as midnight UTC, and formatting that
    ///   anywhere behind UTC -- most of the Americas -- rolls it back to the previous day.
    /// - **A bare four-digit year passes through.** It is all an M4B tag carries, and parsing it
    ///   would invent a January 1st that the file never claimed.
    ///
    /// Anything else unparseable yields nil and the chip is dropped, which is what the website
    /// does with it too.
    static func manifestDate(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count == 4, trimmed.allSatisfy(\.isNumber) { return trimmed }
        guard let date = parseManifestDate(trimmed) else { return nil }
        return utcDateFormatter.string(from: date)
    }

    private static func parseManifestDate(_ value: String) -> Date? {
        for formatter in isoFormatters {
            if let date = formatter.date(from: value) { return date }
        }
        return plainDateFormatter.date(from: value)
    }

    private static let isoFormatters: [ISO8601DateFormatter] = {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return [plain, withFraction]
    }()

    /// For `2019-05-20` with no time at all, which `ISO8601DateFormatter` rejects when it is
    /// asked for an internet date-time.
    private static let plainDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let utcDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()
}

#if DEBUG
public extension BookDetailViewModel {
    static func preview(
        book: Book,
        percentRead: Double? = nil,
        highlights: [StoredHighlight] = [],
        bookmarks: [StoredBookmark] = [],
        notes: [StoredNote] = []
    ) -> BookDetailViewModel {
        let database = try! IshiDatabase.inMemory()
        let api = APIClient()
        let model = BookDetailViewModel(
            book: book,
            positions: PositionRepository(api: api, database: database),
            annotations: AnnotationsRepository(api: api, database: database),
            api: api
        )
        model.percentRead = percentRead
        model.highlights = highlights
        model.bookmarks = bookmarks
        model.notes = notes
        return model
    }

    /// A book with every optional field populated, which is the layout that actually has to hold
    /// together -- the sparse case is the easy one.
    ///
    /// `nonisolated` so it can be a default argument: those are evaluated in a nonisolated
    /// context however `@MainActor` the function they belong to -- the same rule that broke the
    /// snapshot target's compile in Phase 2.
    nonisolated static var previewBook: Book {
        Book(
            title: "A Title Long Enough To Wrap Onto A Second Line",
            subtitle: "And A Subtitle Under It",
            author: "Sample Author 23",
            cover: "",
            url: "/read/manifest/detail",
            addedAt: 1_733_000_000_000,
            series: BookSeries(name: "Sample Series 6", position: 3),
            description: String(
                repeating: "A description long enough to need several lines of body text, which is "
                    + "what the real ones look like. ",
                count: 3
            ),
            publisher: "Sample Publisher",
            published: "2019-04-02",
            modified: "2024-11-30",
            tags: ["fiction", "classics", "translated"],
            fileSize: "4.2 MB"
        )
    }

    nonisolated static var previewAudiobook: Book {
        Book(
            title: "Sample Book 173",
            author: "Sample Author 18",
            narrators: ["Test User 3", "Test User 9"],
            cover: "",
            url: "/read/manifest/audio",
            rendition: "Audiobook",
            isAudiobook: true,
            addedAt: 1_733_000_000_000,
            series: BookSeries(name: "Sample Series 6", position: 8),
            description: "An audiobook, which gets a square cover and an exact time remaining.",
            tags: ["memoir"],
            duration: 73_606
        )
    }
}
#endif
