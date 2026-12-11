import XCTest
@testable import IshiReader

/// `JSONValue` is the only thing standing between the website's reading positions and this
/// client, so its round-trip behaviour is the contract worth pinning down hardest.
///
/// The server stores annotation and position items verbatim -- a live round-trip against the real
/// instance confirmed bytes out matched bytes in. That means anything this type fails to carry is
/// data this client destroys the next time the user saves.
final class JSONValueTests: XCTestCase {

    private func roundTrip(_ value: JSONValue) throws -> JSONValue {
        let data = try IshiJSON.encode(value)
        return try IshiJSON.decode(JSONValue.self, from: data)
    }

    // MARK: - Scalars

    func testNullSurvives() throws {
        XCTAssertEqual(try roundTrip(.null), .null)
    }

    /// `Bool` has to be decoded before `Int`. Some Foundation JSON backends will hand back `1`
    /// when asked for an integer from `true`, which would rewrite a boolean as a number on the
    /// way out -- and `syncEnabled: true` becoming `syncEnabled: 1` is the sort of thing the
    /// website's own `=== true` check would then read as false.
    func testBooleansDoNotBecomeNumbers() throws {
        XCTAssertEqual(try roundTrip(.bool(true)), .bool(true))
        XCTAssertEqual(try roundTrip(.bool(false)), .bool(false))

        let decoded = try IshiJSON.decode(JSONValue.self, from: Data(#"{"a":true,"b":1}"#.utf8))
        XCTAssertEqual(decoded["a"], .bool(true))
        XCTAssertEqual(decoded["b"], .int(1))
    }

    func testIntegersStayIntegers() throws {
        // A locator's `position` is an integer; re-encoding it as 42.0 would be noise in every
        // diff of stored server data.
        XCTAssertEqual(try roundTrip(.int(42)), .int(42))
        XCTAssertEqual(try roundTrip(.int(0)), .int(0))
        XCTAssertEqual(try roundTrip(.int(-7)), .int(-7))

        let encoded = try IshiJSON.encode(JSONValue.object(["position": .int(42)]))
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self), #"{"position":42}"#)
    }

    /// The reason every timestamp in this port is a `Double`. 1765000222000.789 is a real stored
    /// value, written by the website's `Date.now()` under a clock that reports fractional
    /// milliseconds. Decoding it as `Int` throws outright; decoding and re-encoding it lossily
    /// would rewrite the creation time of a note this client did not create.
    func testFractionalEpochMillisecondsSurviveExactly() throws {
        let original = 1765000222000.789
        let value = JSONValue.object(["createdAt": .double(original)])

        let encoded = try IshiJSON.encode(value)
        let text = String(decoding: encoded, as: UTF8.self)
        // Logged rather than asserted: the exact textual form is Foundation's choice and may be
        // the shortest round-tripping form or a %.17g expansion depending on the runtime. What
        // matters is the value, asserted below.
        print("fractional timestamp encodes as: \(text)")

        let decoded = try IshiJSON.decode(JSONValue.self, from: encoded)
        let recovered = try XCTUnwrap(decoded["createdAt"]?.doubleValue)
        XCTAssertEqual(
            recovered.bitPattern,
            original.bitPattern,
            "re-encoding must not change the stored value by even one bit"
        )
    }

    func testIntegerTooLargeForInt64FallsBackToDouble() throws {
        let decoded = try IshiJSON.decode(JSONValue.self, from: Data(#"{"n":1e300}"#.utf8))
        XCTAssertEqual(decoded["n"]?.doubleValue, 1e300)
    }

    func testStringsSurvive() throws {
        // Highlights carry user text, and emoji and non-Latin scripts both turn up in it.
        let value = JSONValue.object([
            "highlight": .string("over the ridge \u{2014} pale, \u{3053}\u{3093}\u{306B}\u{3061}\u{306F} \u{1F4D6}")
        ])
        XCTAssertEqual(try roundTrip(value), value)
    }

    // MARK: - Containers

    func testNestedStructureSurvives() throws {
        let value: JSONValue = [
            "href": "chapter-3.xhtml",
            "locations": [
                "progression": 0.4213,
                "position": 42,
                "fragments": ["t=0", "t=12"],
                "nested": ["deep": [1, 2.5, true, nil]],
            ],
        ]
        XCTAssertEqual(try roundTrip(value), value)
    }

    func testEmptyContainersSurvive() throws {
        XCTAssertEqual(try roundTrip(.array([])), .array([]))
        XCTAssertEqual(try roundTrip(.object([:])), .object([:]))
    }

    // MARK: - Accessors

    func testSubscriptsReturnNilForTheWrongShape() {
        let scalar = JSONValue.string("x")
        XCTAssertNil(scalar["anything"])
        XCTAssertNil(scalar[0])

        let array = JSONValue.array([.int(1)])
        XCTAssertNil(array["key"])
        XCTAssertNil(array[5], "out-of-range index must be nil, not a crash")
        XCTAssertEqual(array[0], .int(1))
    }

    func testDoubleValueWidensIntegers() {
        XCTAssertEqual(JSONValue.int(3).doubleValue, 3)
        XCTAssertEqual(JSONValue.double(3.5).doubleValue, 3.5)
        XCTAssertNil(JSONValue.string("3").doubleValue, "no coercion from strings")
        XCTAssertNil(JSONValue.bool(true).doubleValue)
    }

    // MARK: - The thing this type exists for

    /// A website-written locator carries keys no Swift model here declares. If they do not
    /// survive a decode-then-encode, the next position save from iOS would strip them and the
    /// website would reopen the book somewhere else.
    func testUnknownLocatorKeysSurviveAnAnnotationRoundTrip() throws {
        let data = try Fixture.data("userdata_highlights.json")
        let response = try IshiJSON.decode(HighlightsResponse.self, from: data)
        let highlight = try XCTUnwrap(response.items.first)

        let reencoded = try IshiJSON.encode(highlight)
        let again = try IshiJSON.decode(StoredHighlight.self, from: reencoded)

        XCTAssertEqual(again, highlight, "a highlight must survive a save unchanged")
        XCTAssertEqual(
            again.locator?["locations"]?["cssSelector"]?.stringValue,
            "body > section > p:nth-child(12)"
        )
        XCTAssertEqual(
            again.locator?["locations"]?["partialCfi"]?.stringValue,
            "/4/2[chap03]/10/1:0"
        )
        XCTAssertEqual(again.createdAt.bitPattern, highlight.createdAt.bitPattern)
    }

    func testNoteAndBookmarkRoundTripUnchanged() throws {
        let note = try XCTUnwrap(
            try Fixture.decode(NotesResponse.self, from: "userdata_notes.json").items.first
        )
        XCTAssertEqual(
            try IshiJSON.decode(StoredNote.self, from: try IshiJSON.encode(note)),
            note
        )

        let bookmark = try XCTUnwrap(
            try Fixture.decode(BookmarksResponse.self, from: "userdata_bookmarks.json").items.first
        )
        XCTAssertEqual(
            try IshiJSON.decode(StoredBookmark.self, from: try IshiJSON.encode(bookmark)),
            bookmark
        )
    }

    /// The whole Readium manifest, as the real server produced it, through a full cycle. The
    /// broadest available check that nothing in this type drops data on real input.
    func testRealManifestSurvivesARoundTrip() throws {
        let manifest = try Fixture.decode(JSONValue.self, from: "readium_manifest.json")
        XCTAssertEqual(try roundTrip(manifest), manifest)
    }

    func testEveryCaptureSurvivesARoundTrip() throws {
        for name in try Fixture.allJSONNames() {
            let value = try IshiJSON.decode(JSONValue.self, from: try Fixture.data(name))
            XCTAssertEqual(try roundTrip(value), value, "\(name) did not survive a round trip")
        }
    }
}
