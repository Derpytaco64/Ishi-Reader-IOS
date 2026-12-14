import BackgroundTasks
import XCTest
@testable import IshiReader

/// When the drain runs, as far as any of it can be checked without a device.
///
/// The triggers themselves are three lines of SwiftUI and a `NWPathMonitor` callback, none of
/// which a headless test can fire. What *is* checkable is the part that silently does nothing
/// when it is wrong: the edge rule that decides what counts as the network coming back, and the
/// identifier the background task is submitted under.
final class SyncTriggerTests: XCTestCase {

    // MARK: - What counts as a restore

    /// The baseline. Whatever the first update says, the app has only just started watching and
    /// foreground entry has already drained -- firing here would double every launch.
    func testTheFirstUpdateIsNeverARestore() {
        var tracker = ReachabilityTracker()
        XCTAssertFalse(tracker.update(isSatisfied: true))

        var fromDown = ReachabilityTracker()
        XCTAssertFalse(fromDown.update(isSatisfied: false))
    }

    func testComingBackAfterAnOutageIsARestore() {
        var tracker = ReachabilityTracker()
        _ = tracker.update(isSatisfied: true)

        XCTAssertFalse(tracker.update(isSatisfied: false))
        XCTAssertTrue(tracker.update(isSatisfied: true), "down then up is the whole point")
    }

    /// A phone hands off between Wi-Fi and cellular all day, and each hop is another satisfied
    /// path. None of them is a restore, and draining on each would be a push per hop.
    func testStayingConnectedIsNotARestore() {
        var tracker = ReachabilityTracker()
        _ = tracker.update(isSatisfied: true)

        XCTAssertFalse(tracker.update(isSatisfied: true))
        XCTAssertFalse(tracker.update(isSatisfied: true))
    }

    func testStayingOfflineIsNotARestore() {
        var tracker = ReachabilityTracker()
        _ = tracker.update(isSatisfied: false)

        XCTAssertFalse(tracker.update(isSatisfied: false))
    }

    // MARK: - The background request

    func testTheRequestIsSubmittedUnderThePermittedIdentifier() throws {
        let permitted = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
            "BGTaskSchedulerPermittedIdentifiers missing from Info.plist"
        )
        XCTAssertTrue(
            permitted.contains(BackgroundSync.identifier),
            "a submission for an unlisted identifier throws, and nothing on screen would say so"
        )
        XCTAssertEqual(BackgroundSync.request().identifier, BackgroundSync.identifier)
    }

    func testTheRequestAsksForALaterSlotRatherThanImmediately() throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let begin = try XCTUnwrap(BackgroundSync.request(now: now).earliestBeginDate)

        XCTAssertEqual(begin.timeIntervalSince(now), BackgroundSync.earliestDelay, accuracy: 1)
        XCTAssertGreaterThanOrEqual(BackgroundSync.earliestDelay, 15 * 60)
    }

    /// Declared, or the app is never woken at all.
    func testBackgroundFetchIsDeclared() throws {
        let modes = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        )
        XCTAssertTrue(modes.contains("fetch"), "\(modes)")
    }
}
