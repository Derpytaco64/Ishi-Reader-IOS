import XCTest
@testable import IshiReader

/// The shelf icon list is a transcription of the website's own, and a transcription is exactly the
/// kind of thing that goes wrong silently: a dropped entry, a duplicated emoji, a multi-codepoint
/// sequence typed slightly differently. A shelf's icon is stored as this string and shown on every
/// client, so a near-miss renders as the wrong picture rather than as an error.
final class ShelfIconsTests: XCTestCase {

    /// The count is written down on purpose. If the website's list grows, this fails and the two
    /// are reconciled deliberately rather than drifting apart unnoticed.
    func testTheListIsTheExpectedSize() {
        XCTAssertEqual(shelfIconChoices.count, 557)
    }

    func testNoIconAppearsTwice() {
        let icons = shelfIconChoices.map(\.icon)
        XCTAssertEqual(
            icons.count,
            Set(icons).count,
            "the picker uses the emoji as its identity, so a duplicate would collapse two rows"
        )
    }

    func testEveryChoiceHasALabel() {
        XCTAssertTrue(shelfIconChoices.allSatisfy { !$0.label.isEmpty })
        XCTAssertTrue(shelfIconChoices.allSatisfy { !$0.icon.isEmpty })
    }

    /// The website's list deliberately excludes skin-tone and gender modifiers, zero-width-joiner
    /// sequences and the country flags -- all easy to get subtly wrong by hand. If one has crept
    /// in, the transcription has gone off the source.
    func testNoJoinedOrModifiedSequencesCreptIn() {
        for choice in shelfIconChoices {
            XCTAssertFalse(
                choice.icon.unicodeScalars.contains { $0.value == 0x200D },
                "\(choice.label) contains a zero-width joiner"
            )
            XCTAssertFalse(
                choice.icon.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) },
                "\(choice.label) contains a skin-tone modifier"
            )
            XCTAssertFalse(
                choice.icon.unicodeScalars.contains { (0x1F1E6...0x1F1FF).contains($0.value) },
                "\(choice.label) is a regional-indicator flag"
            )
        }
    }

    /// One grapheme each: the picker lays these out in a fixed 44pt cell, and a two-character
    /// entry would overflow it.
    func testEveryIconIsASingleCharacter() {
        for choice in shelfIconChoices {
            XCTAssertEqual(choice.icon.count, 1, "\(choice.label) is \(choice.icon.count) characters")
        }
    }

    func testTheDefaultIsOneOfTheChoices() {
        XCTAssertEqual(defaultShelfIcon, "\u{1F4DA}", "the website's own default")
        XCTAssertTrue(shelfIconChoices.contains { $0.icon == defaultShelfIcon })
    }

    // MARK: - Searching

    func testAnEmptyQueryReturnsEverything() {
        XCTAssertEqual(shelfIconChoices.matching("").count, shelfIconChoices.count)
        XCTAssertEqual(shelfIconChoices.matching("   ").count, shelfIconChoices.count)
    }

    func testSearchMatchesLabelsCaseInsensitively() {
        let matches = shelfIconChoices.matching("CAT")
        XCTAssertFalse(matches.isEmpty)
        XCTAssertTrue(matches.allSatisfy { $0.label.lowercased().contains("cat") })
    }

    func testSearchMatchesPartOfAWord() {
        XCTAssertFalse(shelfIconChoices.matching("book").isEmpty)
    }

    func testANoMatchIsAnEmptyResult() {
        XCTAssertTrue(shelfIconChoices.matching("there is no emoji called this").isEmpty)
    }
}
