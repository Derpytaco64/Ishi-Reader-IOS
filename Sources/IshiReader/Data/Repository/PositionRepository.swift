import Foundation
import GRDB

/// Where in a book the reader is.
///
/// Local-first, exactly as on Android: every read and write goes to SQLite, which is the
/// on-device source of truth, and nothing the reader does is ever allowed to block on or fail
/// because of connectivity. A save marks its row `pendingSync` and leaves pushing it to
/// `reconcile`.
///
/// The locator itself is passed through untouched as `JSONValue` -- see `PositionResponse` for
/// why modelling it here would move the user's place in the book.
public actor PositionRepository {

    /// Time box on the per-book server check. Matches Android's `withTimeoutOrNull(5_000)`.
    static let refreshTimeout: Double = 5

    private let api: APIClient
    private let database: IshiDatabase

    public init(api: APIClient, database: IshiDatabase) {
        self.api = api
        self.database = database
    }

    // MARK: - Reading

    /// The best-known locator for this book, or nil if it has never been opened anywhere.
    ///
    /// Always tries a quick server check first, so a position set on the website or another
    /// device shows up on the *first* open rather than the second. Safe offline: the check is
    /// time-boxed and failure just leaves the local row as it was.
    public func position(manifestURL: String) async -> JSONValue? {
        _ = await reconcile(manifestURL: manifestURL)
        return await localPosition(manifestURL: manifestURL)
    }

    /// The locally stored locator with no network call at all.
    public func localPosition(manifestURL: String) async -> JSONValue? {
        await record(manifestURL: manifestURL)?.locator
    }

    /// `manifestUrl` to when *this device* last saved a position for it, for every book ever
    /// opened here.
    ///
    /// `Book.lastReadAt` is server truth as of the last successful library fetch. A book read on
    /// this device since then -- offline included -- has advanced this table without touching
    /// that snapshot, so Home's Continue Reading and Last Series Read take the later of the two
    /// rather than trusting `lastReadAt` alone.
    public func localLastReadTimestamps() async -> [String: Int64] {
        let records = (try? await database.writer.read { database in
            try PositionRecord.fetchAll(database)
        }) ?? []
        return Dictionary(records.map { ($0.manifestUrl, $0.updatedAtMillis) }, uniquingKeysWith: max)
    }

    /// 0...100 percent straight from SQLite, or nil if the book has never been started.
    ///
    /// Never touches the network, so it is cheap enough for every cover in a grid to ask for.
    /// Prefers the page-accurate exact-percent cache over the coarser locator-derived figure --
    /// the same preference the detail screen and the reader's footer use, so the three can never
    /// disagree about one book.
    public func localPercent(manifestURL: String) async -> Double? {
        let percents = await localPercents(manifestURLs: [manifestURL])
        return percents[manifestURL]
    }

    /// `localPercent` for many books in two queries rather than two per book -- what a grid of
    /// covers actually needs.
    public func localPercents(manifestURLs: [String]) async -> [String: Double] {
        guard !manifestURLs.isEmpty else { return [:] }

        let percents: [String: Double] = (try? await database.writer.read { database in
            var percents: [String: Double] = [:]
            let positions = try PositionRecord
                .filter(manifestURLs.contains(Column("manifestUrl")))
                .fetchAll(database)
            for position in positions {
                guard let progression = position.progression else { continue }
                percents[position.manifestUrl] = roundPercent(progression)
            }
            // Second, so it overwrites: the page-accurate figure wins where there is one.
            let exact = try ExactPercentRecord
                .filter(manifestURLs.contains(Column("manifestUrl")))
                .fetchAll(database)
            for row in exact {
                percents[row.manifestUrl] = row.percent
            }
            return percents
        }) ?? [:]

        return percents.filter { $0.value > 0 }
    }

    // MARK: - Writing

    /// Saves a locator as produced by the navigator. Local-first: the row lands immediately and
    /// is marked for the next sync, so this never fails and never waits on the network.
    public func savePosition(manifestURL: String, locator: JSONValue) async {
        await write(PositionRecord.saving(manifestUrl: manifestURL, locator: locator, pendingSync: true))
    }

    /// Caches a display percent, entirely separately from `savePosition`: no pending flag, no
    /// round trip, and nothing here ever factors into `reconcile`'s conflict rule. Callers save
    /// it alongside a position when they have a page-accurate figure to offer, and the two writes
    /// are independent -- this one lagging never affects whether the position synced.
    public func saveExactPercent(manifestURL: String, percent: Double) async {
        try? await database.writer.write { database in
            try ExactPercentRecord(manifestUrl: manifestURL, percent: percent).upsert(database)
        }
    }

    /// Drops the cached exact percent, which the reader's "recalculate page numbers" action does
    /// alongside clearing the page-count sweep it was derived from. `localPercent` falls back to
    /// the locator's progression until the next paginated save repopulates it.
    public func clearExactPercent(manifestURL: String) async {
        try? await database.writer.write { database in
            _ = try ExactPercentRecord.deleteOne(database, key: manifestURL)
        }
    }

    // MARK: - Sync

    /// Compares one book's local position against the server's and decides which sticks.
    ///
    /// **The rule is that a pending local write always wins, with no comparison.** Android
    /// arrived at that the hard way, and the reasoning ports exactly:
    ///
    /// - Adopting whichever side had the higher `totalProgression` meant paging deliberately
    ///   backwards to re-read a chapter never stuck; the next check re-adopted the server's older,
    ///   further-along save and snapped the reader forward again.
    /// - Comparing save timestamps instead depends on the phone's and the server's clocks
    ///   agreeing. A phone running even slightly behind decides the server is newer on *every*
    ///   check, so a pending local write is dropped without ever being pushed. Since the server's
    ///   position file is also what `Book.lastReadAt` is derived from, that presented as positions
    ///   -- and all of Home -- being permanently frozen while online.
    ///
    /// `pendingSync` is the clock-free signal for "this device has an intentional unsynced
    /// write", so checking it first and unconditionally leaves only one question: does *this*
    /// device have something to push.
    ///
    /// Returns whether the book is now settled. False means "try again later", not "an error was
    /// shown to someone".
    @discardableResult
    public func reconcile(manifestURL: String) async -> Bool {
        guard await api.isConfigured else { return false }

        let local = await record(manifestURL: manifestURL)

        if let local, local.pendingSync {
            return await push(local)
        }
        return await adoptServerPosition(manifestURL: manifestURL, local: local)
    }

    /// Pushes every row this device is holding, for the foreground drain. Returns true when
    /// nothing is left pending.
    @discardableResult
    public func flushPending() async -> Bool {
        let pending = (try? await database.writer.read { database in
            try PositionRecord.filter(Column("pendingSync") == true).fetchAll(database)
        }) ?? []

        var allSettled = true
        for record in pending {
            if await push(record) == false { allSettled = false }
        }
        return allSettled
    }

    public func hasPendingPositions() async -> Bool {
        let count = (try? await database.writer.read { database in
            try PositionRecord.filter(Column("pendingSync") == true).fetchCount(database)
        }) ?? 0
        return count > 0
    }

    // MARK: - Internals

    private func push(_ local: PositionRecord) async -> Bool {
        do {
            try await withTimeLimit(seconds: Self.refreshTimeout) { [api] in
                try await api.send(IshiAPI.setPosition(manifestURL: local.manifestUrl, locator: local.locator))
            }
        } catch {
            Log.sync.debug("position push deferred for one book: \(error.localizedDescription, privacy: .public)")
            return false
        }

        // Re-read rather than clearing the flag off the snapshot we started with. While actively
        // reading, a newer locator can easily land while this request is in flight; stamping the
        // old one back as "synced" would both revert it and stop anything from retrying, so the
        // real latest position would never reach the server. If it moved underneath us, leave the
        // row pending and report this as unfinished.
        let settled = (try? await database.writer.write { database -> Bool in
            guard let current = try PositionRecord.fetchOne(database, key: local.manifestUrl),
                  current.locator == local.locator
            else { return false }
            var updated = current
            updated.pendingSync = false
            try updated.update(database)
            return true
        }) ?? false

        return settled
    }

    private func adoptServerPosition(manifestURL: String, local: PositionRecord?) async -> Bool {
        let response: PositionResponse
        do {
            response = try await withTimeLimit(seconds: Self.refreshTimeout) { [api] in
                try await api.send(IshiAPI.position(manifestURL: manifestURL), as: PositionResponse.self)
            }
        } catch {
            return false
        }

        // Only write when the server actually differs from what is already stored. This check is
        // what keeps Home stable: it runs this reconcile once per previously-read book on every
        // refresh, and the server has *some* locator for any book read anywhere, so writing
        // unconditionally re-stamped `updatedAtMillis` to "now" even when nothing had changed --
        // which made Continue Reading and Last Series Read reshuffle at random on every reload,
        // "last read" having jumped to whatever happened to be checked most recently.
        guard let serverLocator = response.locator, serverLocator != local?.locator else { return true }

        // Kept at this device's own read time -- 0 when it has never read the book -- rather than
        // stamped "now". `/api/userdata/position` answers with the locator alone and no time of
        // its own, and `localLastReadTimestamps` means "when *this device* last saved a position",
        // which Home takes the later of against the server's `lastReadAt`. Stamping "now" here is
        // the same bug as the guard above, one step earlier: on a first sighting there is no local
        // row to compare against, so a fresh install would mark every previously-read book as read
        // today and Continue Reading would come out in whatever order these checks finished in.
        await write(
            PositionRecord.saving(
                manifestUrl: manifestURL,
                locator: serverLocator,
                pendingSync: false,
                at: local?.updatedAtMillis ?? 0
            )
        )
        return true
    }

    private func record(manifestURL: String) async -> PositionRecord? {
        try? await database.writer.read { database in
            try PositionRecord.fetchOne(database, key: manifestURL)
        }
    }

    private func write(_ record: PositionRecord) async {
        do {
            try await database.writer.write { database in
                try record.upsert(database)
            }
        } catch {
            Log.database.error("couldn't save a reading position: \(error.localizedDescription, privacy: .public)")
        }
    }
}
