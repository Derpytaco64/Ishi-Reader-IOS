import XCTest
@testable import IshiReader

/// The reader's settings blob, on disk.
final class ReaderPreferencesStoreTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: ReaderPreferencesStore!

    override func setUp() {
        super.setUp()
        suiteName = "ReaderPreferencesStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        store = ReaderPreferencesStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        store = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testAnEmptyStoreReturnsDefaults() {
        XCTAssertEqual(store.settings(), ReaderSettings())
    }

    func testSavedSettingsComeBack() {
        let settings = ReaderSettings(theme: .dark, fontSize: 1.7, lineHeight: .relaxed)

        store.save(settings)

        XCTAssertEqual(store.settings(), settings)
        // And through a second store over the same defaults, which is what a relaunch is.
        XCTAssertEqual(ReaderPreferencesStore(defaults: defaults).settings(), settings)
    }

    /// The reason the Android store keeps two blobs: picking Dark while reading a manga used to
    /// change the next EPUB opened too. Phase 7 writes the comic side; the separation has to hold
    /// before then or it will be built on top of a shared value.
    func testTheComicBlobIsSeparateFromTheEPUBOne() {
        store.save(ReaderSettings(theme: .light, fontSize: 1.0), isComic: false)
        store.save(ReaderSettings(theme: .dark, fontSize: 2.0), isComic: true)

        XCTAssertEqual(store.settings(isComic: false).theme, .light)
        XCTAssertEqual(store.settings(isComic: false).fontSize, 1.0)
        XCTAssertEqual(store.settings(isComic: true).theme, .dark)
        XCTAssertEqual(store.settings(isComic: true).fontSize, 2.0)
    }

    /// A malformed blob must not stop a book opening. In a sideloaded app there is no way for the
    /// reader to clear it, so defaults-and-overwrite is the only recoverable behaviour.
    func testAMalformedBlobFallsBackToDefaultsRatherThanThrowing() {
        defaults.set(Data("not json".utf8), forKey: "reader_settings_json")

        XCTAssertEqual(store.settings(), ReaderSettings())

        // And the next save repairs it rather than leaving the bad value in place.
        store.save(ReaderSettings(fontSize: 1.2))
        XCTAssertEqual(store.settings().fontSize, 1.2)
    }

    /// A value of the wrong *type* under the key is the other shape this goes wrong in -- an
    /// older build that stored a string, say. `data(forKey:)` returns nil rather than trapping.
    func testAValueOfTheWrongTypeFallsBackToDefaults() {
        defaults.set("a string, not a blob", forKey: "reader_settings_json")

        XCTAssertEqual(store.settings(), ReaderSettings())
    }

    func testClearingForgetsBothBlobs() {
        store.save(ReaderSettings(theme: .dark), isComic: false)
        store.save(ReaderSettings(theme: .light), isComic: true)

        store.clear()

        XCTAssertEqual(store.settings(isComic: false), ReaderSettings())
        XCTAssertEqual(store.settings(isComic: true), ReaderSettings())
    }
}
