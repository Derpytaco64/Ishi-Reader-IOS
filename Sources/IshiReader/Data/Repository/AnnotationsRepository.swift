import Foundation
import GRDB

/// What the store below needs to know about one annotation list to keep it in sync.
///
/// Highlights, bookmarks and notes have the same server shape -- GET the list, POST an
/// upsert-by-id, DELETE by id -- so one implementation covers all three rather than three copies
/// of it. Android reaches the same place by passing a serializer and three closures into
/// `LocalFirstAnnotationStore`; a protocol with static requirements is the Swift spelling of the
/// same thing, and it has the advantage that `all(StoredNote.self, ...)` cannot be handed the
/// highlights endpoint by mistake.
public protocol AnnotationItem: Codable, Sendable, Identifiable where ID == String {
    /// The list response the GET route answers with -- `{ "items": [...] }` for all three.
    associatedtype ListResponse: Decodable & Sendable

    /// Which rows in the shared cache and outbox tables belong to this type.
    static var annotationKind: AnnotationKind { get }

    static func listEndpoint(manifestURL: String) -> Endpoint
    static func upsertEndpoint(manifestURL: String, item: Self) throws -> Endpoint
    static func deleteEndpoint(manifestURL: String, id: String) -> Endpoint
    static func items(in response: ListResponse) -> [Self]
}

extension StoredHighlight: AnnotationItem {
    public typealias ListResponse = HighlightsResponse

    public static var annotationKind: AnnotationKind { .highlight }

    public static func listEndpoint(manifestURL: String) -> Endpoint {
        IshiAPI.highlights(manifestURL: manifestURL)
    }

    public static func upsertEndpoint(manifestURL: String, item: StoredHighlight) throws -> Endpoint {
        try IshiAPI.upsertHighlight(manifestURL: manifestURL, item: item)
    }

    public static func deleteEndpoint(manifestURL: String, id: String) -> Endpoint {
        IshiAPI.deleteHighlight(manifestURL: manifestURL, id: id)
    }

    public static func items(in response: HighlightsResponse) -> [StoredHighlight] { response.items }
}

extension StoredBookmark: AnnotationItem {
    public typealias ListResponse = BookmarksResponse

    public static var annotationKind: AnnotationKind { .bookmark }

    public static func listEndpoint(manifestURL: String) -> Endpoint {
        IshiAPI.bookmarks(manifestURL: manifestURL)
    }

    public static func upsertEndpoint(manifestURL: String, item: StoredBookmark) throws -> Endpoint {
        try IshiAPI.upsertBookmark(manifestURL: manifestURL, item: item)
    }

    public static func deleteEndpoint(manifestURL: String, id: String) -> Endpoint {
        IshiAPI.deleteBookmark(manifestURL: manifestURL, id: id)
    }

    public static func items(in response: BookmarksResponse) -> [StoredBookmark] { response.items }
}

extension StoredNote: AnnotationItem {
    public typealias ListResponse = NotesResponse

    public static var annotationKind: AnnotationKind { .note }

    public static func listEndpoint(manifestURL: String) -> Endpoint {
        IshiAPI.notes(manifestURL: manifestURL)
    }

    public static func upsertEndpoint(manifestURL: String, item: StoredNote) throws -> Endpoint {
        try IshiAPI.upsertNote(manifestURL: manifestURL, item: item)
    }

    public static func deleteEndpoint(manifestURL: String, id: String) -> Endpoint {
        IshiAPI.deleteNote(manifestURL: manifestURL, id: id)
    }

    public static func items(in response: NotesResponse) -> [StoredNote] { response.items }
}

/// Highlights, bookmarks and notes: one local-first store over the three id-keyed lists the
/// server scopes by `manifestUrl`.
///
/// **Local-first, and this one needs no merge arithmetic at all.** Every write is an
/// upsert-by-id or a delete-by-id, so applying it to the cache, queuing it, and replaying it an
/// hour later cannot disturb anything else in the list -- which is exactly what makes a reading
/// position (a whole-value overwrite, see `PositionRepository`) the harder case and this one the
/// easy one. A highlight made on a train is on screen immediately and pushed when there is a
/// network again.
///
/// **A read always re-applies this device's own queued writes on top.** Without that, a
/// highlight made a second ago disappears from the panel the moment a GET that raced it comes
/// back, because the server has not seen it yet. Android hit this and the overlay is its fix.
///
/// **The retry is thinner than Android's, deliberately, and only until Phase 5.** Android drains
/// the outbox from a WorkManager job that retries on its own schedule. There is no equivalent
/// here yet, so a push that fails is retried when the list is next read for that book -- which is
/// every time the annotations panel opens. That is weaker than a background drain and stronger
/// than nothing; `BGTaskScheduler` belongs with the rest of the offline work in Phase 5, and the
/// outbox rows this leaves behind are what it will drain.
///
/// An `actor` for the same reason as the other repositories: the read-modify-write on the cached
/// list has to be serialised against itself, and the reader and the panel both write to it.
public actor AnnotationsRepository {

    /// Time box on the per-list fetch. The session allows 30 seconds, which is far too long to
    /// hold a panel the user has just opened when the answer is already in SQLite.
    static let fetchTimeout: Double = 5

    private let api: APIClient
    private let database: IshiDatabase

    public init(api: APIClient, database: IshiDatabase) {
        self.api = api
        self.database = database
    }

    // MARK: - Reading

    /// The list as the server has it, falling back to the cache, with this device's queued writes
    /// applied on top either way.
    ///
    /// Also an opportunity to retry: anything still queued for this book is pushed first, so a
    /// write made offline settles the next time its panel is opened.
    public func all<Item: AnnotationItem>(
        _ type: Item.Type,
        manifestURL: String
    ) async -> [Item] {
        await retryPending(type, manifestURL: manifestURL)

        let base: [Item]
        if let fetched = await fetch(type, manifestURL: manifestURL) {
            await writeCache(fetched, manifestURL: manifestURL)
            base = fetched
        } else {
            base = await readCache(type, manifestURL: manifestURL)
        }

        return await applyOutbox(type, to: base, manifestURL: manifestURL)
    }

    /// The same list with no network call at all -- what the book detail screen wants, and what
    /// the reader falls back on offline.
    public func cached<Item: AnnotationItem>(
        _ type: Item.Type,
        manifestURL: String
    ) async -> [Item] {
        let base = await readCache(type, manifestURL: manifestURL)
        return await applyOutbox(type, to: base, manifestURL: manifestURL)
    }

    // MARK: - Writing

    /// Creates or edits one item. Upsert-by-id is the only write the server has, so this is also
    /// how a highlight's colour changes and how a note's text is edited.
    public func save<Item: AnnotationItem>(_ item: Item, manifestURL: String) async {
        var items = await readCache(Item.self, manifestURL: manifestURL)
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        } else {
            items.append(item)
        }
        await writeCache(items, manifestURL: manifestURL)

        guard let encoded = try? IshiJSON.value(item) else {
            // Cannot be queued, so it cannot be retried either. The cache write above still
            // stands, which is the one thing that must not be lost.
            Log.sync.error("couldn't encode an annotation for the outbox; it will not be pushed")
            return
        }

        await queue(
            AnnotationOutboxRecord(
                kind: Item.annotationKind,
                manifestUrl: manifestURL,
                itemId: item.id,
                opType: .upsert,
                item: encoded
            )
        )
        await push(Item.self, id: item.id, manifestURL: manifestURL)
    }

    public func delete<Item: AnnotationItem>(
        _ type: Item.Type,
        id: String,
        manifestURL: String
    ) async {
        let items = await readCache(type, manifestURL: manifestURL).filter { $0.id != id }
        await writeCache(items, manifestURL: manifestURL)

        await queue(
            AnnotationOutboxRecord(
                kind: Item.annotationKind,
                manifestUrl: manifestURL,
                itemId: id,
                opType: .delete,
                item: nil
            )
        )
        await push(type, id: id, manifestURL: manifestURL)
    }

    /// Every queued write for every book, replayed oldest first.
    ///
    /// The per-book retry in `all(_:manifestURL:)` only ever reaches the book whose panel is
    /// open; this is what Phase 5's drain calls, and the two are the same push underneath. A row
    /// whose kind this build does not know is left alone rather than dropped: a future phase adds
    /// kinds to this enum (Android already has `COMPLETED_READ` and `COMPLETED_LISTEN`), and an
    /// older build meeting a newer row should not be the thing that deletes it.
    ///
    /// Returns whether the outbox is now empty.
    public func flushOutbox() async -> Bool {
        var settled = true
        for row in await allOutboxRows() {
            let pushed: Bool
            switch row.kind {
            case .highlight: pushed = await push(StoredHighlight.self, id: row.itemId, manifestURL: row.manifestUrl)
            case .bookmark: pushed = await push(StoredBookmark.self, id: row.itemId, manifestURL: row.manifestUrl)
            case .note: pushed = await push(StoredNote.self, id: row.itemId, manifestURL: row.manifestUrl)
            }
            if !pushed { settled = false }
        }
        return settled
    }

    /// Whether this device is holding any annotation write at all, for the drain to skip a pass
    /// that would do nothing.
    public func hasPendingWrites() async -> Bool {
        let count = (try? await database.writer.read { database in
            try AnnotationOutboxRecord.fetchCount(database)
        }) ?? 0
        return count > 0
    }

    /// Whether this device is still holding writes for one book, for the panel to say so.
    public func hasPendingWrites(manifestURL: String) async -> Bool {
        let count = (try? await database.writer.read { database in
            try AnnotationOutboxRecord
                .filter(Column("manifestUrl") == manifestURL)
                .fetchCount(database)
        }) ?? 0
        return count > 0
    }

    // MARK: - Network

    private func fetch<Item: AnnotationItem>(
        _ type: Item.Type,
        manifestURL: String
    ) async -> [Item]? {
        guard await api.isConfigured else { return nil }
        do {
            let response = try await withTimeLimit(seconds: Self.fetchTimeout) { [api] in
                try await api.send(
                    Item.listEndpoint(manifestURL: manifestURL),
                    as: Item.ListResponse.self
                )
            }
            return Item.items(in: response)
        } catch {
            Log.sync.debug(
                "annotation fetch fell back to the cache: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    /// Sends one queued row and clears it if the server took it. A failure is left queued, which
    /// is the whole point of the outbox.
    ///
    /// Returns whether the row is now gone -- pushed, or dropped as unreadable. False means it is
    /// still queued and worth retrying, which is what the drain reports upwards.
    @discardableResult
    private func push<Item: AnnotationItem>(
        _ type: Item.Type,
        id: String,
        manifestURL: String
    ) async -> Bool {
        guard await api.isConfigured else { return false }
        guard let row = await outboxRow(kind: Item.annotationKind, manifestURL: manifestURL, id: id) else {
            return true
        }

        let endpoint: Endpoint
        switch row.opType {
        case .upsert:
            // Sent from the row rather than from the caller's value, so what reaches the server
            // is what is queued. If those two ever disagree, the queue is the one that will be
            // retried, and a push of anything else would leave the two permanently out of step.
            guard
                let item = row.item,
                let data = try? IshiJSON.encode(item),
                let decoded = try? IshiJSON.decode(Item.self, from: data),
                let built = try? Item.upsertEndpoint(manifestURL: manifestURL, item: decoded)
            else {
                Log.sync.error("a queued annotation could not be re-read; dropping it")
                await clearOutboxRow(kind: Item.annotationKind, manifestURL: manifestURL, id: id)
                return true
            }
            endpoint = built
        case .delete:
            endpoint = Item.deleteEndpoint(manifestURL: manifestURL, id: id)
        }

        do {
            try await withTimeLimit(seconds: Self.fetchTimeout) { [api] in
                try await api.send(endpoint)
            }
            await clearOutboxRow(kind: Item.annotationKind, manifestURL: manifestURL, id: id)
            return true
        } catch {
            Log.sync.debug(
                "annotation push deferred: \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    private func retryPending<Item: AnnotationItem>(
        _ type: Item.Type,
        manifestURL: String
    ) async {
        let rows = await outboxRows(kind: Item.annotationKind, manifestURL: manifestURL)
        for row in rows {
            await push(type, id: row.itemId, manifestURL: manifestURL)
        }
    }

    // MARK: - Cache

    private func readCache<Item: AnnotationItem>(
        _ type: Item.Type,
        manifestURL: String
    ) async -> [Item] {
        let record = try? await database.writer.read { database in
            try AnnotationCacheRecord
                .filter(Column("kind") == Item.annotationKind && Column("manifestUrl") == manifestURL)
                .fetchOne(database)
        }
        guard let items = record?.items else { return [] }

        // One unreadable entry costs only itself. The alternative -- decoding the array as a
        // whole -- would empty a book's entire highlight list over a single row written by a
        // client that had a field this one does not, which is the mistake `LibraryPrefsRepository`
        // documents on the prefs blob.
        return items.compactMap { value in
            guard let data = try? IshiJSON.encode(value) else { return nil }
            return try? IshiJSON.decode(Item.self, from: data)
        }
    }

    private func writeCache<Item: AnnotationItem>(_ items: [Item], manifestURL: String) async {
        let encoded = items.compactMap { try? IshiJSON.value($0) }
        let record = AnnotationCacheRecord(
            kind: Item.annotationKind,
            manifestUrl: manifestURL,
            items: encoded
        )
        do {
            try await database.writer.write { database in
                try record.upsert(database)
            }
        } catch {
            Log.database.error("couldn't cache an annotation list: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Outbox

    private func queue(_ record: AnnotationOutboxRecord) async {
        do {
            try await database.writer.write { database in
                try record.upsert(database)
            }
        } catch {
            Log.database.error("couldn't queue an annotation write: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func outboxRows(
        kind: AnnotationKind,
        manifestURL: String
    ) async -> [AnnotationOutboxRecord] {
        (try? await database.writer.read { database in
            try AnnotationOutboxRecord
                .filter(Column("kind") == kind && Column("manifestUrl") == manifestURL)
                // Oldest first, so a create queued before an edit of the same item is replayed in
                // the order the reader made them.
                .order(Column("updatedAtMillis"))
                .fetchAll(database)
        }) ?? []
    }

    /// Every queued row across every book, oldest first -- the same order a single book's replay
    /// uses, for the same reason: a create queued before an edit of the same item has to go first.
    private func allOutboxRows() async -> [AnnotationOutboxRecord] {
        (try? await database.writer.read { database in
            try AnnotationOutboxRecord.order(Column("updatedAtMillis")).fetchAll(database)
        }) ?? []
    }

    private func outboxRow(
        kind: AnnotationKind,
        manifestURL: String,
        id: String
    ) async -> AnnotationOutboxRecord? {
        try? await database.writer.read { database in
            try AnnotationOutboxRecord
                .filter(
                    Column("kind") == kind
                        && Column("manifestUrl") == manifestURL
                        && Column("itemId") == id
                )
                .fetchOne(database)
        }
    }

    private func clearOutboxRow(kind: AnnotationKind, manifestURL: String, id: String) async {
        _ = try? await database.writer.write { database in
            try AnnotationOutboxRecord
                .filter(
                    Column("kind") == kind
                        && Column("manifestUrl") == manifestURL
                        && Column("itemId") == id
                )
                .deleteAll(database)
        }
    }

    /// Replays this device's queued writes over a list from the server or the cache.
    ///
    /// Order is kept by hand rather than by collecting into a dictionary: Swift dictionaries are
    /// unordered where Kotlin's `linkedMapOf` is not, and a list that reshuffles itself on every
    /// read would make the cache's own contents churn for no reason. The UI sorts into book order
    /// anyway, so this is about the stored list being stable, not about what is on screen.
    private func applyOutbox<Item: AnnotationItem>(
        _ type: Item.Type,
        to base: [Item],
        manifestURL: String
    ) async -> [Item] {
        let rows = await outboxRows(kind: Item.annotationKind, manifestURL: manifestURL)
        guard !rows.isEmpty else { return base }

        var items = base
        for row in rows {
            switch row.opType {
            case .delete:
                items.removeAll { $0.id == row.itemId }
            case .upsert:
                guard
                    let value = row.item,
                    let data = try? IshiJSON.encode(value),
                    let item = try? IshiJSON.decode(Item.self, from: data)
                else { continue }

                if let index = items.firstIndex(where: { $0.id == row.itemId }) {
                    items[index] = item
                } else {
                    items.append(item)
                }
            }
        }
        return items
    }
}
