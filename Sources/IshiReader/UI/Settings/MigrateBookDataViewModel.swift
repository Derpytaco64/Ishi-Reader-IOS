import Foundation

/// Where the migration flow has got to. Four steps, as on Android and on the website: pick what to
/// move, pick where to move it, agree to overwrite, done.
public enum MigrateStep: String, Sendable {
    case source
    case destination
    case confirm
    case done
}

/// What a book has to lose or gain, shown beside each pick so the choice is made with the numbers
/// in view rather than from the title alone.
///
/// Android shows reading time and completed reads here too. Those repositories arrive in Phase 8;
/// the route moves that data either way, and the confirmation text says so.
public struct BookDataSummary: Equatable, Sendable {

    public let percent: Double?
    public let isAudiobook: Bool
    public let highlights: Int
    public let bookmarks: Int
    public let notes: Int

    public init(
        percent: Double?,
        isAudiobook: Bool,
        highlights: Int = 0,
        bookmarks: Int = 0,
        notes: Int = 0
    ) {
        self.percent = percent
        self.isAudiobook = isAudiobook
        self.highlights = highlights
        self.bookmarks = bookmarks
        self.notes = notes
    }

    /// The chips, in order. An audiobook has no annotation lists on this client yet, so it gets
    /// its progress and nothing it cannot answer for.
    public var chips: [String] {
        var chips = [percent.map { "Progress: \(formatPercent($0 / 100))" } ?? "Progress: Not started"]
        guard !isAudiobook else { return chips }
        chips.append("Highlights: \(highlights)")
        chips.append("Bookmarks: \(bookmarks)")
        chips.append("Notes: \(notes)")
        return chips
    }
}

/// The Migrate Book Data flow.
///
/// Two book pickers and a confirmation. The destination list excludes the source -- migrating a
/// book onto itself is the one choice that is never meaningful -- and the confirmation is explicit
/// because the route overwrites: whatever the destination had is gone.
@MainActor
@Observable
public final class MigrateBookDataViewModel {

    public private(set) var books: [Book] = []
    public private(set) var isLoadingBooks = true
    public private(set) var step: MigrateStep = .source

    public private(set) var source: Book?
    public private(set) var sourceSummary: BookDataSummary?
    public private(set) var isLoadingSourceSummary = false

    public private(set) var destination: Book?
    public private(set) var destinationSummary: BookDataSummary?
    public private(set) var isLoadingDestinationSummary = false

    public private(set) var isSubmitting = false
    public private(set) var errorMessage: String?

    /// The picker's search box. Shared by both steps: only one list is on screen at a time, and
    /// carrying the query across them is what someone migrating several volumes of one series
    /// would want anyway.
    public var query = ""

    private let library: LibraryRepository
    private let positions: PositionRepository
    private let annotations: AnnotationsRepository
    private let migration: BookMigrationRepository

    public init(
        library: LibraryRepository,
        positions: PositionRepository,
        annotations: AnnotationsRepository,
        migration: BookMigrationRepository
    ) {
        self.library = library
        self.positions = positions
        self.annotations = annotations
        self.migration = migration
    }

    // MARK: - The list

    /// Called each time the sheet opens. Resets whatever a previous run left behind and re-reads
    /// the library, since the whole point of this screen is a book that has just appeared.
    public func start() async {
        step = .source
        source = nil
        sourceSummary = nil
        destination = nil
        destinationSummary = nil
        errorMessage = nil
        query = ""
        isLoadingBooks = true

        books = ((try? await library.fetchBooks()) ?? LibraryFetch(books: [], isStale: true)).books
        isLoadingBooks = false
    }

    /// The books a step can pick from: everything matching the search, minus the one already
    /// picked.
    public func candidates(excluding excluded: Book?) -> [Book] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return books.filter { book in
            guard book.url != excluded?.url else { return false }
            guard !trimmed.isEmpty else { return true }
            return book.title.localizedCaseInsensitiveContains(trimmed)
                || book.author.localizedCaseInsensitiveContains(trimmed)
        }
    }

    // MARK: - Picking

    public func pickSource(_ book: Book) async {
        source = book
        sourceSummary = nil
        query = ""
        isLoadingSourceSummary = true
        let summary = await summary(for: book)
        // Still the book that was picked? A second pick while the first was loading would
        // otherwise land its numbers under the wrong title.
        guard source?.url == book.url else { return }
        sourceSummary = summary
        isLoadingSourceSummary = false
    }

    public func pickDestination(_ book: Book) async {
        destination = book
        destinationSummary = nil
        query = ""
        isLoadingDestinationSummary = true
        let summary = await summary(for: book)
        guard destination?.url == book.url else { return }
        destinationSummary = summary
        isLoadingDestinationSummary = false
    }

    public func changeSource() {
        source = nil
        sourceSummary = nil
        query = ""
    }

    public func changeDestination() {
        destination = nil
        destinationSummary = nil
        query = ""
    }

    public func continueFromSource() {
        guard source != nil else { return }
        step = .destination
    }

    public func continueFromDestination() {
        guard destination != nil else { return }
        step = .confirm
    }

    public func backToDestination() {
        step = .destination
        errorMessage = nil
    }

    // MARK: - Doing it

    public func confirm() async {
        guard let source, let destination, !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        do {
            try await migration.migrate(from: source.manifestURL, to: destination.manifestURL)
            step = .done
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        isSubmitting = false
    }

    // MARK: - Internals

    private func summary(for book: Book) async -> BookDataSummary {
        let manifestURL = book.manifestURL
        let percent = percentFromLocator(await positions.position(manifestURL: manifestURL))

        guard !book.isAudiobook else {
            return BookDataSummary(percent: percent, isAudiobook: true)
        }

        // Sequential rather than concurrent. The repository is an actor and serialises these
        // anyway, so a task group would buy nothing but a harder read.
        let highlights = await annotations.all(StoredHighlight.self, manifestURL: manifestURL)
        let bookmarks = await annotations.all(StoredBookmark.self, manifestURL: manifestURL)
        let notes = await annotations.all(StoredNote.self, manifestURL: manifestURL)

        return BookDataSummary(
            percent: percent,
            isAudiobook: false,
            highlights: highlights.count,
            bookmarks: bookmarks.count,
            notes: notes.count
        )
    }
}

#if DEBUG
public extension MigrateBookDataViewModel {
    /// Parks the flow at a given step for previews and the screenshot harness.
    static func preview(
        books: [Book],
        step: MigrateStep = .source,
        source: Book? = nil,
        sourceSummary: BookDataSummary? = nil,
        destination: Book? = nil,
        destinationSummary: BookDataSummary? = nil,
        isSubmitting: Bool = false,
        errorMessage: String? = nil,
        isLoadingBooks: Bool = false
    ) -> MigrateBookDataViewModel {
        let database = try! IshiDatabase.inMemory()
        let api = APIClient()
        let model = MigrateBookDataViewModel(
            library: LibraryRepository(api: api, database: database),
            positions: PositionRepository(api: api, database: database),
            annotations: AnnotationsRepository(api: api, database: database),
            migration: BookMigrationRepository(api: api)
        )
        model.books = books
        model.isLoadingBooks = isLoadingBooks
        model.step = step
        model.source = source
        model.sourceSummary = sourceSummary
        model.destination = destination
        model.destinationSummary = destinationSummary
        model.isSubmitting = isSubmitting
        model.errorMessage = errorMessage
        return model
    }
}
#endif
