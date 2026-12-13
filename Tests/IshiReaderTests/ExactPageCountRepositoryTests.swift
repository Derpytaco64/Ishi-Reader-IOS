import XCTest
@testable import IshiReader

/// The page-count cache: what makes a sweep a once-per-layout cost rather than a once-per-open
/// one, and what lets an interrupted sweep resume.
final class ExactPageCountRepositoryTests: XCTestCase {

    private var database: IshiDatabase!
    private var repository: ExactPageCountRepository!

    private let manifest = "/read/manifest/aGVsbG8%3D"
    private let other = "/read/manifest/d29ybGQ%3D"
    private let counts = ["c1.xhtml": 10, "c2.xhtml": 5, "c3.xhtml": 20]

    override func setUp() async throws {
        try await super.setUp()
        database = try IshiDatabase.inMemory()
        repository = ExactPageCountRepository(database: database)
    }

    override func tearDown() async throws {
        repository = nil
        database = nil
        try await super.tearDown()
    }

    private func key(_ manifestURL: String, _ fingerprint: String = "fp-a") -> String {
        ExactPageCountRepository.cacheKey(manifestURL: manifestURL, fingerprint: fingerprint)
    }

    func testNothingIsCachedToBeginWith() async {
        let cached = await repository.counts(forKey: key(manifest))

        XCTAssertNil(cached)
    }

    func testASweepComesBack() async {
        await repository.save(counts, forKey: key(manifest))

        let cached = await repository.counts(forKey: key(manifest))

        XCTAssertEqual(cached, counts)
    }

    /// The whole point of the fingerprint: the same book at different settings is a different
    /// measurement, and serving one for the other would show page numbers from a layout the
    /// reader is not looking at.
    func testADifferentLayoutIsADifferentCacheEntry() async {
        await repository.save(counts, forKey: key(manifest, "fp-a"))

        let other = await repository.counts(forKey: key(manifest, "fp-b"))

        XCTAssertNil(other)
        let original = await repository.counts(forKey: key(manifest, "fp-a"))
        XCTAssertEqual(original, counts)
    }

    func testADifferentBookIsADifferentCacheEntry() async {
        await repository.save(counts, forKey: key(manifest))

        let cached = await repository.counts(forKey: key(other))

        XCTAssertNil(cached)
    }

    // MARK: - Partials

    /// A partial must never be served as a finished sweep: it would show a total short by
    /// however much of the book has not been measured.
    func testAPartialIsNotReturnedAsACompleteSweep() async {
        await repository.savePartial(["c1.xhtml": 10], forKey: key(manifest))

        let complete = await repository.counts(forKey: key(manifest))
        let partial = await repository.partialCounts(forKey: key(manifest))

        XCTAssertNil(complete)
        XCTAssertEqual(partial, ["c1.xhtml": 10])
    }

    /// And a finished sweep must not be mistaken for a resume point either -- the two keys are
    /// genuinely separate rows, not one row read two ways.
    func testACompleteSweepIsNotReturnedAsAPartial() async {
        await repository.save(counts, forKey: key(manifest))

        let partial = await repository.partialCounts(forKey: key(manifest))

        XCTAssertNil(partial)
    }

    /// Each checkpoint supersedes the last wholesale, because each is a superset of it.
    func testACheckpointReplacesThePreviousOne() async {
        await repository.savePartial(["c1.xhtml": 10], forKey: key(manifest))
        await repository.savePartial(["c1.xhtml": 10, "c2.xhtml": 5], forKey: key(manifest))

        let partial = await repository.partialCounts(forKey: key(manifest))

        XCTAssertEqual(partial, ["c1.xhtml": 10, "c2.xhtml": 5])
    }

    func testClearingAPartialLeavesTheFinishedSweep() async {
        await repository.save(counts, forKey: key(manifest))
        await repository.savePartial(["c1.xhtml": 10], forKey: key(manifest))

        await repository.clearPartial(forKey: key(manifest))

        let partial = await repository.partialCounts(forKey: key(manifest))
        let complete = await repository.counts(forKey: key(manifest))
        XCTAssertNil(partial)
        XCTAssertEqual(complete, counts)
    }

    // MARK: - Recalculate

    /// "Recalculate page numbers" has to clear every layout for the book, not just the one on
    /// screen: a resource that timed out and fell back to one page is wrong under whatever
    /// layout measured it.
    func testDeletingForABookClearsEveryLayoutAndItsPartials() async {
        await repository.save(counts, forKey: key(manifest, "fp-a"))
        await repository.save(counts, forKey: key(manifest, "fp-b"))
        await repository.savePartial(["c1.xhtml": 3], forKey: key(manifest, "fp-c"))
        await repository.save(counts, forKey: key(other, "fp-a"))

        await repository.deleteAll(manifestURL: manifest)

        let a = await repository.counts(forKey: key(manifest, "fp-a"))
        let b = await repository.counts(forKey: key(manifest, "fp-b"))
        let c = await repository.partialCounts(forKey: key(manifest, "fp-c"))
        XCTAssertNil(a)
        XCTAssertNil(b)
        XCTAssertNil(c, "a recalculate must not leave a checkpoint to resume from")

        // And the other book is untouched, which a too-greedy prefix would break.
        let untouched = await repository.counts(forKey: key(other, "fp-a"))
        XCTAssertEqual(untouched, counts)
    }

    /// The delete is a prefix match, so a manifest URL that is a prefix of another book's must
    /// not take that other book's sweeps with it.
    func testDeletingOneBookSparesABookWhoseURLExtendsIt() async {
        await repository.save(counts, forKey: key("/read/manifest/abc"))
        await repository.save(counts, forKey: key("/read/manifest/abcdef"))

        await repository.deleteAll(manifestURL: "/read/manifest/abc")

        let gone = await repository.counts(forKey: key("/read/manifest/abc"))
        let kept = await repository.counts(forKey: key("/read/manifest/abcdef"))
        XCTAssertNil(gone)
        XCTAssertEqual(kept, counts, "the separator is what keeps one URL from matching another")
    }

    /// A manifest URL containing SQL's own wildcards must still delete exactly one book. Real
    /// manifest URLs are base64, which has no `%` -- but they are percent-encoded in places, and
    /// `%` is `LIKE`'s "any characters".
    func testAURLContainingAWildcardDoesNotDeleteEverything() async {
        await repository.save(counts, forKey: key("/read/manifest/a%_b"))
        await repository.save(counts, forKey: key(other))

        await repository.deleteAll(manifestURL: "/read/manifest/a%_b")

        let spared = await repository.counts(forKey: key(other))
        XCTAssertEqual(spared, counts, "a wildcard in one book's URL must not match another's")
    }

    /// An empty map is absence, not a measured book of zero pages -- otherwise a sweep that
    /// measured nothing would read back as a finished one and the footer would show "of 0".
    func testAnEmptyResultIsTreatedAsNoCache() async {
        await repository.save([:], forKey: key(manifest))

        let cached = await repository.counts(forKey: key(manifest))

        XCTAssertNil(cached)
    }
}
