import XCTest
import SwiftUI
@testable import IshiReader

/// Shelves: a list whose rows pair an emoji with a name, and a grid that changes meaning when
/// "Manage Books" is on. Both are places where a wrong-looking screen passes every assertion --
/// an emoji column that does not line up because glyph widths differ, a long shelf name crowding
/// the count, or a member-picker grid that gives no visible sign which covers are already on the
/// shelf.
@MainActor
final class ShelvesScreenshots: XCTestCase {

    private func capture(
        _ model: ShelvesViewModel,
        named name: String,
        coverSize: CoverSize = .medium,
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            NavigationStack {
                ShelvesContent(model: model, coverSize: coverSize, onSelect: { _ in })
            },
            named: name,
            devices: devices
        )
    }

    private var shelves: [CustomShelf] { ShelvesViewModel.previewShelves }
    private var books: [Book] { LibraryViewModel.previewBooks }

    /// Four shelves of varying name length and book count, including an empty one and one whose
    /// name has to wrap.
    func testOverviewList() throws {
        try capture(
            .preview(shelves: shelves, books: books),
            named: "Shelves-1-Overview",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    func testOneShelfsBooks() throws {
        try capture(
            .preview(shelves: shelves, books: books, selectedShelfID: "shelf-1"),
            named: "Shelves-2-Books"
        )
    }

    /// Manage mode shows the *whole* library with the shelf's members ticked, so adding and
    /// removing are one gesture in one place. The ticks are the whole point of the screenshot.
    func testManagingMembers() throws {
        try capture(
            .preview(
                shelves: shelves,
                books: books,
                selectedShelfID: "shelf-1",
                isManagingBooks: true
            ),
            named: "Shelves-3-Managing",
            devices: [.phone, .phoneSmall]
        )
    }

    /// An empty shelf says what to do about it, rather than showing a blank grid that reads as a
    /// loading state that never finished.
    func testAnEmptyShelf() throws {
        try capture(
            .preview(shelves: shelves, books: books, selectedShelfID: "shelf-3"),
            named: "Shelves-4-Empty-Shelf"
        )
    }

    func testNoShelvesYet() throws {
        try capture(.preview(books: books), named: "Shelves-5-No-Shelves")
    }

    /// A shelf holding a book that is no longer in the library: the entry is dropped silently, so
    /// the count and the grid have to agree -- this shelf claims five and the library has three.
    func testEntriesForDeletedBooksAreNotCounted() throws {
        let stale = CustomShelf(
            id: "stale",
            name: "Has Deleted Books",
            icon: "\u{1F5D1}",
            books: (1...5).map { ShelfBookEntry(url: "/read/manifest/gone-\($0)", addedAt: Double($0)) }
                + [ShelfBookEntry(url: books[0].url, addedAt: 9)]
        )
        try capture(.preview(shelves: [stale], books: books), named: "Shelves-6-Stale-Entries")
    }

    func testDeleteConfirmationPending() throws {
        try capture(
            .preview(shelves: shelves, books: books, pendingDeleteShelfID: "shelf-1"),
            named: "Shelves-7-Delete-Pending"
        )
    }

    func testOffline() throws {
        try capture(.preview(shelves: shelves, books: books, isStale: true), named: "Shelves-8-Offline")
    }

    func testUnreachableWithNothingCached() throws {
        try capture(
            .preview(
                errorMessage: "Couldn't reach the server, and there's no saved library on this device yet."
            ),
            named: "Shelves-9-Unreachable"
        )
    }

    func testLargeCovers() throws {
        try capture(
            .preview(shelves: shelves, books: books, selectedShelfID: "shelf-4"),
            named: "Shelves-10-Covers-Large",
            coverSize: .large,
            devices: [.phoneSmall, .pad]
        )
    }
}

/// The create/rename form, which is mostly a 557-cell emoji grid. Worth looking at because the
/// cell size, the selected-cell highlight and the grid's own density are all judgement calls that
/// only read as right or wrong by eye.
@MainActor
final class ShelfFormScreenshots: XCTestCase {

    private func capture(
        named name: String,
        shelfName: String,
        icon: String,
        isEditing: Bool,
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            NavigationStack {
                ShelfFormBody(
                    name: .constant(shelfName),
                    icon: .constant(icon),
                    isEditing: isEditing,
                    canSubmit: !shelfName.trimmingCharacters(in: .whitespaces).isEmpty,
                    onCancel: {},
                    onSubmit: {}
                )
            },
            named: name,
            devices: devices
        )
    }

    func testCreating() throws {
        try capture(
            named: "ShelfForm-1-New",
            shelfName: "Reading Next",
            icon: defaultShelfIcon,
            isEditing: false,
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// The empty-name state, where Create has to be visibly unavailable rather than failing on tap.
    func testCreatingWithNoNameYet() throws {
        try capture(named: "ShelfForm-2-Blank", shelfName: "", icon: defaultShelfIcon, isEditing: false)
    }

    func testRenaming() throws {
        try capture(
            named: "ShelfForm-3-Rename",
            shelfName: "Favourites",
            icon: "\u{2B50}",
            isEditing: true
        )
    }
}
