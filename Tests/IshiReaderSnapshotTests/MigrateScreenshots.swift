import XCTest
import SwiftUI
@testable import IshiReader

/// The migration flow, step by step.
///
/// Worth four pictures rather than one: this is the only screen in the app that destroys data on
/// purpose, and each step has to make the next thing that will happen obvious -- which book is
/// being moved, which one is about to be overwritten, and what it is about to lose.
@MainActor
final class MigrateScreenshots: XCTestCase {

    /// The two entries that bring anyone here: one book, edited, now listed twice. Same title,
    /// same author, different dates -- which is the only thing that tells them apart.
    private let books = [
        Book(
            title: "Dubliners",
            author: "James Joyce",
            cover: "",
            url: "/read/manifest/old",
            addedAt: 1_733_000_000_000
        ),
        Book(
            title: "Dubliners",
            author: "James Joyce",
            cover: "",
            url: "/read/manifest/new",
            addedAt: 1_765_300_000_000
        ),
        Book(
            title: "A Title Long Enough To Need Two Lines On A Narrow Phone",
            author: "Sample Author 12",
            cover: "",
            url: "/read/manifest/long"
        ),
        Book(title: "An Audiobook", author: "A Narrator", cover: "", url: "/read/manifest/audio", isAudiobook: true),
    ]

    private func capture(
        _ model: MigrateBookDataViewModel,
        named name: String,
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        let settings = AppSettings()
        try ScreenshotHarness.capture(
            MigrateBookDataContent(model: model)
                .appSettings(settings)
                .ishiTheme(mode: settings.theme, accentColor: settings.accentColor),
            named: name,
            devices: devices
        )
    }

    /// The first step: a library where two entries share a title, which is the situation that
    /// brings anyone here. The author line is what tells them apart, so it has to be legible.
    func testPickingTheSource() throws {
        try capture(
            .preview(books: books),
            named: "Migrate-1-Pick-Source",
            devices: [.phone, .phoneSmall]
        )
    }

    /// A picked book with its numbers. These are the whole reason the step exists: the choice is
    /// made from the counts, not from the title.
    func testThePickedSourceShowsItsNumbers() throws {
        try capture(
            .preview(
                books: books,
                source: books[0],
                sourceSummary: BookDataSummary(
                    percent: 64.2,
                    isAudiobook: false,
                    highlights: 23,
                    bookmarks: 4,
                    notes: 11
                )
            ),
            named: "Migrate-2-Source-Picked"
        )
    }

    /// The destination, which has almost nothing -- the usual shape of this: a fresh entry made
    /// by a metadata edit.
    func testThePickedDestination() throws {
        try capture(
            .preview(
                books: books,
                step: .destination,
                source: books[0],
                destination: books[1],
                destinationSummary: BookDataSummary(percent: nil, isAudiobook: false)
            ),
            named: "Migrate-3-Destination-Picked"
        )
    }

    /// The confirmation. Everything here is in the error colour on purpose: it is the last screen
    /// before something irreversible.
    func testTheConfirmation() throws {
        try capture(
            .preview(books: books, step: .confirm, source: books[0], destination: books[1]),
            named: "Migrate-4-Confirm",
            devices: [.phone, .phoneSmall]
        )
    }

    /// And the same screen when the server said no. The two picks are still there, because the
    /// only thing that went wrong was the network.
    func testTheConfirmationAfterAFailure() throws {
        try capture(
            .preview(
                books: books,
                step: .confirm,
                source: books[0],
                destination: books[1],
                errorMessage: "Couldn't migrate book data (500)"
            ),
            named: "Migrate-5-Confirm-Failed"
        )
    }

    func testTheFinishedState() throws {
        try capture(
            .preview(books: books, step: .done, source: books[0], destination: books[1]),
            named: "Migrate-6-Done"
        )
    }

    /// Nothing in the library at all, which is a real state on a fresh install and the one most
    /// likely to render as an empty box with no explanation.
    func testAnEmptyLibrary() throws {
        try capture(.preview(books: []), named: "Migrate-7-Empty")
    }
}
