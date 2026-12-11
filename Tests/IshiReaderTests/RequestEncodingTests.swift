import XCTest
@testable import IshiReader

/// What the app sends, not what it receives. These bodies are validated by hand-written checks in
/// the server's route files rather than by a schema, and the checks are picky in ways Swift's
/// synthesised encoder gets wrong by default.
final class RequestEncodingTests: XCTestCase {

    private func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try IshiJSON.encode(value), as: UTF8.self)
    }

    /// The one request where Swift's default behaviour is a bug.
    ///
    /// `/api/userdata/listeningTime` validates with
    /// `(startedAt !== null && typeof startedAt !== "number")` and 400s on failure. An absent key
    /// reads as `undefined`, which fails both halves of that test. Swift's synthesised
    /// `encode(to:)` uses `encodeIfPresent` for optionals and would omit the key entirely, so
    /// every "stopped listening" flush -- the exact moment a nil `startedAt` is sent -- would be
    /// rejected, and the user's audiobook progress would stop syncing.
    func testListeningTimeRequestSendsAnExplicitNullStartedAt() throws {
        let request = ListeningTimeRequest(
            manifestUrl: "https://readium.example.test/webpub/abc/manifest.json",
            accumulatedSeconds: 1234.5,
            startedAt: nil
        )
        let text = try json(request)
        XCTAssertTrue(
            text.contains("\"startedAt\":null"),
            "startedAt must be an explicit null, not omitted; got \(text)"
        )

        // And the field still carries a value when there is one.
        let running = ListeningTimeRequest(
            manifestUrl: "https://readium.example.test/webpub/abc/manifest.json",
            accumulatedSeconds: 1234.5,
            startedAt: 1765000222000.789
        )
        XCTAssertFalse(try json(running).contains("\"startedAt\":null"))
    }

    /// An upsert sends the item back as the client holds it. Because the server writes it
    /// verbatim, anything lost here is lost in storage.
    func testAnnotationUpsertPreservesTheItemExactly() throws {
        let original = try XCTUnwrap(
            try Fixture.decode(NotesResponse.self, from: "userdata_notes.json").items.first
        )
        let request = NoteUpsertRequest(
            manifestUrl: "https://readium.example.test/webpub/abc/manifest.json",
            item: original
        )

        let decoded = try IshiJSON.decode(
            NoteUpsertRequest.self,
            from: try IshiJSON.encode(request)
        )
        XCTAssertEqual(decoded.item, original)
        XCTAssertEqual(decoded.item.createdAt.bitPattern, original.createdAt.bitPattern)
        XCTAssertEqual(
            try XCTUnwrap(decoded.item.updatedAt).bitPattern,
            try XCTUnwrap(original.updatedAt).bitPattern
        )
    }

    /// A position save hands back the locator the navigator produced, untouched. Phase 4 will
    /// feed real Readium locators through here; for now the website's own captured locator is the
    /// harder case, because it has keys this client never reads.
    func testPositionRequestPassesTheLocatorThrough() throws {
        let locator = try XCTUnwrap(
            try Fixture.decode(PositionResponse.self, from: "userdata_position.json").locator
        )
        let request = PositionRequest(manifestUrl: "https://example.test/m.json", locator: locator)
        let decoded = try IshiJSON.decode(
            PositionRequest.self,
            from: try IshiJSON.encode(request)
        )
        XCTAssertEqual(decoded.locator, locator)
    }

    /// Kotlin needed `encodeDefaults = true` here: kotlinx omits a property that happens to equal
    /// its declared default, so saving the literal value "dark" serialised to `{}` and the server
    /// rejected the missing field. Swift always encodes a non-optional property, so the hazard
    /// does not exist -- asserted anyway, because it is the kind of thing a later refactor to
    /// optionals would quietly reintroduce.
    func testLoginAppearanceFieldsAlwaysSendTheirValue() throws {
        XCTAssertEqual(try json(LoginThemeModeField(loginThemeMode: "dark")),
                       #"{"loginThemeMode":"dark"}"#)
        // Doubled delimiters: a colour literal puts `"#` inside the string, which would close a
        // single-`#` raw string early.
        XCTAssertEqual(try json(LoginAccentColorField(loginAccentColor: "#2f6fed")),
                       ##"{"loginAccentColor":"#2f6fed"}"##)
    }

    /// The library-prefs route does a shallow top-level merge, so a patch must contain only the
    /// keys being changed -- sending a whole prefs object would clobber the website's own keys.
    func testLibraryPrefsPatchIsJustTheChangedKeys() throws {
        let patch: [String: JSONValue] = [
            "theme": "dark",
            "accentColor": "#EDDA49",
        ]
        XCTAssertEqual(
            try json(patch),
            ##"{"accentColor":"#EDDA49","theme":"dark"}"##
        )
    }

    /// An explicit null in a patch means "clear this field", which is not the same as omitting
    /// it. Both have to be expressible.
    func testLibraryPrefsPatchCanClearAKey() throws {
        let patch: [String: JSONValue] = ["accentColor": .null]
        XCTAssertEqual(try json(patch), #"{"accentColor":null}"#)
    }

    func testCredentialRequestsUseTheServerFieldNames() throws {
        XCTAssertEqual(
            try json(LoginRequest(username: "Guest", password: "x")),
            #"{"password":"x","username":"Guest"}"#
        )
        XCTAssertEqual(
            try json(ChangePasswordRequest(currentPassword: "a", newPassword: "b")),
            #"{"currentPassword":"a","newPassword":"b"}"#
        )
    }
}
