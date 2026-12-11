import Foundation
import GRDB

/// The server's library-prefs blob: one freeform per-user JSON object that the server
/// shallow-merges on every write.
///
/// It backs a lot of unrelated things -- theme, accent colour, cover size, Home shelf order and
/// visibility, custom shelves, Continue Reading dismissals, AniList links -- and the website
/// writes keys this client has never heard of. Two rules follow from that and neither is
/// optional:
///
/// * **Only ever send the keys being changed.** The merge is shallow, so posting a whole object
///   built from what this client understands would delete everything it does not.
/// * **Read each key independently.** Android decodes the whole blob through one struct inside a
///   `runCatching`, which means a single value it cannot parse resets *everything* to defaults.
///   That is not hypothetical: the website writes a numeric pixel width into `coverSize` where
///   both mobile clients write "small"/"medium"/"large", so any account that has touched the
///   website's cover-size slider silently loses its theme and accent colour on Android. Here a
///   bad value costs only its own field.
///
/// An `actor` because the read-patch-push-clear cycle has to be serialised against itself and
/// against the background flush. Android needs an explicit `Mutex` shared with its sync worker
/// for this; the reason is worth restating, because the failure it prevents is quiet: custom
/// shelves and shelf order are sent as a whole-value replace rather than a diff, so a flush that
/// captured the pending patch, lost a race to a newer inline write, and then pushed its own
/// now-stale copy would silently roll back the newer edit -- wiping, say, a shelf created in that
/// window.
public actor LibraryPrefsRepository {

    private enum Key {
        static let continueReadingDismissed = "continueReadingDismissed"
        static let customShelves = "customShelves"
        static let theme = "theme"
        static let accentColor = "accentColor"
        static let coverSize = "coverSize"
        static let shelfOrder = "shelfOrder"
        static let shelfVisibility = "shelfVisibility"
        /// The *website's* name for shelf visibility. Read as a fallback, never written -- see
        /// `shelfVisibility(from:)`.
        static let websiteShelfPrefs = "shelfPrefs"
        static let aniListLinks = "anilistLinks"
    }

    private let api: APIClient
    private let database: IshiDatabase

    public init(api: APIClient, database: IshiDatabase) {
        self.api = api
        self.database = database
    }

    // MARK: - Typed reads

    /// Manifest URL to the moment it was dismissed. Keeps a finished book out of Continue
    /// Reading without hiding it from the library.
    public func continueReadingDismissed() async -> [String: Double] {
        guard let object = await prefsBlob()[Key.continueReadingDismissed]?.objectValue else {
            return [:]
        }
        return object.compactMapValues(\.doubleValue)
    }

    public func setContinueReadingDismissed(_ dismissed: [String: Double]) async {
        let value = JSONValue.object(dismissed.mapValues { JSONValue.double($0) })
        await patch([Key.continueReadingDismissed: value])
    }

    /// A flat array under library-prefs, not an object keyed by id: the array's own order *is*
    /// display order.
    public func customShelves() async -> [CustomShelf] {
        await decode([CustomShelf].self, from: Key.customShelves) ?? []
    }

    /// Always writes the whole list back, matching the website's own "mutate a local copy and
    /// send it in full" pattern rather than diffing individual shelves.
    public func setCustomShelves(_ shelves: [CustomShelf]) async {
        guard let value = try? encode(shelves) else { return }
        await patch([Key.customShelves: value])
    }

    public func aniListLinks() async -> [String: AniListLink] {
        await decode([String: AniListLink].self, from: Key.aniListLinks) ?? [:]
    }

    /// Pass a nil `link` to unlink `seriesKey` entirely. Rewrites the whole map, same convention
    /// as `setCustomShelves`.
    public func setAniListLink(seriesKey: String, link: AniListLink?) async {
        var links = await aniListLinks()
        if let link { links[seriesKey] = link } else { links.removeValue(forKey: seriesKey) }
        guard let value = try? encode(links) else { return }
        await patch([Key.aniListLinks: value])
    }

    /// The settings drawer's state, with each field read on its own -- see the type's own comment
    /// for why that matters.
    public func settings() async -> AppSettings {
        let blob = await prefsBlob()
        return AppSettings(
            theme: ThemeMode.fromKey(blob[Key.theme]?.stringValue),
            accentColor: blob[Key.accentColor]?.stringValue,
            // A website-written numeric pixel width has no `stringValue`, so this falls back to
            // medium and leaves every other field alone.
            coverSize: CoverSize.fromKey(blob[Key.coverSize]?.stringValue),
            shelfOrder: Self.shelfOrder(from: blob[Key.shelfOrder]),
            shelfVisibility: Self.shelfVisibility(from: blob)
        )
    }

    public func patchSettings(_ settings: AppSettings) async {
        var patchValue: [String: JSONValue] = [
            Key.theme: .string(settings.theme.key),
            Key.coverSize: .string(settings.coverSize.key),
            Key.shelfOrder: .array(settings.shelfOrder.map { .string($0.key) }),
            Key.shelfVisibility: .object(
                Dictionary(
                    uniqueKeysWithValues: settings.shelfVisibility.map { ($0.key.key, JSONValue.bool($0.value)) }
                )
            ),
        ]
        // An explicit null is how "no accent colour, use the app default" is expressed -- omitting
        // the key would mean "leave whatever is there", which is the opposite.
        patchValue[Key.accentColor] = settings.accentColor.map { .string($0) } ?? .null
        await patch(patchValue)
    }

    // MARK: - The blob

    /// The whole blob: fetched and cached when the server can be reached, the cached copy
    /// otherwise, with any pending offline patch always applied on top.
    ///
    /// That last part is not belt-and-braces. A read immediately after an offline edit can reach
    /// the server before the outbox has flushed, and without the overlay it would briefly show
    /// the pre-edit value -- the accent colour the user just changed flicking back for a frame.
    public func prefsBlob() async -> [String: JSONValue] {
        var base: [String: JSONValue]
        do {
            let response = try await api.send(IshiAPI.libraryPrefs(), as: LibraryPrefsResponse.self)
            base = response.libraryPrefs?.objectValue ?? [:]
            try? await writeCache(base)
        } catch {
            base = await cachedBlob()
        }
        return base.merging(await pendingPatch()) { _, pending in pending }
    }

    /// Local-first. The patch lands in the cache and the outbox *before* the network is touched,
    /// so an edit survives the app being killed mid-request, and then one best-effort push goes
    /// out carrying the whole accumulated pending patch rather than just this call's delta -- that
    /// also clears anything an earlier offline edit left behind instead of stranding it behind a
    /// newer one.
    ///
    /// Deliberately does not report failure. From the caller's point of view the edit *is* saved;
    /// a failed push leaves the outbox row for the next flush.
    public func patch(_ fields: [String: JSONValue]) async {
        let merged = await cachedBlob().merging(fields) { _, new in new }
        let pending = await pendingPatch().merging(fields) { _, new in new }

        try? await writeCache(merged)
        try? await writePendingPatch(pending)

        do {
            try await api.send(try IshiAPI.patchLibraryPrefs(pending))
            try? await clearPendingPatch()
        } catch {
            Log.sync.info("library-prefs push failed; \(pending.count) key(s) left in the outbox")
        }
    }

    /// Pushes whatever the outbox still owes the server. The drain the sync layer calls on
    /// foreground entry and on network restore.
    ///
    /// Returns false when there was something to send and it did not go through, so the caller
    /// can decide whether to retry; true when the outbox is empty or has just been cleared.
    @discardableResult
    public func flushPendingPatch() async -> Bool {
        let pending = await pendingPatch()
        guard !pending.isEmpty else { return true }
        do {
            try await api.send(try IshiAPI.patchLibraryPrefs(pending))
            try? await clearPendingPatch()
            return true
        } catch {
            return false
        }
    }

    public func hasPendingPatch() async -> Bool {
        !(await pendingPatch()).isEmpty
    }

    // MARK: - Field decoding

    private func decode<T: Decodable>(_ type: T.Type, from key: String) async -> T? {
        guard let value = await prefsBlob()[key] else { return nil }
        // Tolerant on purpose: one malformed shelf must not take the rest of the blob down with
        // it, which is the whole point of reading key by key.
        return try? IshiJSON.decode(type, from: try IshiJSON.encode(value))
    }

    private func encode<T: Encodable>(_ value: T) throws -> JSONValue {
        try IshiJSON.decode(JSONValue.self, from: try IshiJSON.encode(value))
    }

    /// Known ids in their stored order, then any default shelf the stored list did not mention.
    /// That trailing append is what stops a shelf added in a later version from being invisible
    /// to anyone whose saved order predates it.
    private static func shelfOrder(from value: JSONValue?) -> [HomeShelfID] {
        guard let stored = value?.arrayValue else { return HomeShelfID.defaultOrder }
        let ordered = stored.compactMap { $0.stringValue.flatMap(HomeShelfID.fromKey) }
        guard !ordered.isEmpty else { return HomeShelfID.defaultOrder }
        return ordered + HomeShelfID.defaultOrder.filter { !ordered.contains($0) }
    }

    /// Reads this client's own `shelfVisibility`, falling back to the website's `shelfPrefs`.
    ///
    /// The two clients write different keys for the same setting -- an existing divergence, not
    /// one introduced here. Android reads only its own, so a user who hid a shelf on the website
    /// sees it reappear on mobile. Reading the website's key as a *fallback* fixes that for
    /// anyone who has only ever used the website, while keeping this client's own value
    /// authoritative once it has written one, so the two cannot flip-flop. Nothing is ever
    /// written back to `shelfPrefs`: reconciling the two names properly is the server's job.
    private static func shelfVisibility(from blob: [String: JSONValue]) -> [HomeShelfID: Bool] {
        let source = blob[Key.shelfVisibility]?.objectValue
            ?? blob[Key.websiteShelfPrefs]?.objectValue
        guard let source else { return [:] }

        var visibility: [HomeShelfID: Bool] = [:]
        for (key, value) in source {
            guard let id = HomeShelfID.fromKey(key), let visible = value.boolValue else { continue }
            visibility[id] = visible
        }
        return visibility
    }

    // MARK: - Storage

    private func cachedBlob() async -> [String: JSONValue] {
        let record = try? await database.writer.read { database in
            try CachedLibraryPrefsRecord.fetchOne(database, key: singletonRowID)
        }
        return record?.prefs.objectValue ?? [:]
    }

    private func writeCache(_ blob: [String: JSONValue]) async throws {
        try await database.writer.write { database in
            try CachedLibraryPrefsRecord(prefs: .object(blob)).save(database)
        }
    }

    private func pendingPatch() async -> [String: JSONValue] {
        let record = try? await database.writer.read { database in
            try PendingLibraryPrefsPatchRecord.fetchOne(database, key: singletonRowID)
        }
        return record?.patch ?? [:]
    }

    private func writePendingPatch(_ patch: [String: JSONValue]) async throws {
        try await database.writer.write { database in
            try PendingLibraryPrefsPatchRecord(patch: patch).save(database)
        }
    }

    private func clearPendingPatch() async throws {
        try await database.writer.write { database in
            _ = try PendingLibraryPrefsPatchRecord.deleteAll(database)
        }
    }
}
