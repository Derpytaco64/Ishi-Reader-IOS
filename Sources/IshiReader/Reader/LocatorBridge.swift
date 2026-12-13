import Foundation
import ReadiumShared

/// Moves a reading position between Readium's `Locator` and the shape this app stores it in.
///
/// Two separate `JSONValue` types are in play and they are not related: this app's own, which
/// `PositionRepository` stores and `/api/userdata/position` carries verbatim, and Readium's,
/// which its model types parse from. Inside this module the bare name resolves to the app's, so
/// Readium's is spelled out wherever it appears below.
///
/// Serialized JSON is the bridge, rather than mapping two enums case by case. That is the format
/// the position actually travels in -- the server stores whatever the first client wrote and
/// hands it back unexamined -- so a round trip through it is the thing worth being faithful to,
/// and a case-by-case mapping would be a second implementation of the same format that could
/// disagree with the first.
enum LocatorBridge {

    /// A stored position as Readium's `Locator`, or nil if it is not one.
    ///
    /// Two attempts, because a position is shared across clients that have not always written the
    /// same thing. The modern form carries a reading-order-relative href (`OEBPS/ch1.xhtml`);
    /// older writers used an absolute one, pointing at whatever local server was serving the book
    /// at the time, and the toolkit parses those only through its `legacyJSONString` path. A
    /// position written years ago by another device is exactly the case this has to survive.
    static func locator(from value: JSONValue) -> Locator? {
        guard let data = try? IshiJSON.encode(value) else { return nil }

        if let json = try? ReadiumShared.JSONValue(jsonData: data),
           let locator = try? Locator(json: json) {
            return locator
        }

        guard let string = String(data: data, encoding: .utf8) else { return nil }
        return try? Locator(legacyJSONString: string)
    }

    /// A `Locator` in the shape `PositionRepository` stores and the server round-trips.
    static func json(from locator: Locator) -> JSONValue? {
        guard let data = try? locator.jsonData() else { return nil }
        return try? IshiJSON.decode(JSONValue.self, from: data)
    }

    /// The stored position resolved against *this* copy of the book, or nil to open at the start.
    ///
    /// Not a formality. A locator's href is not a reliable key across clients, and the website's
    /// own reader says why in as many words: this app opens a book from its own downloaded file,
    /// parsed by the Swift toolkit's archive reader, while the website reads the manifest the Go
    /// Readium server generates from those same bytes. Two independent parsers of one file can
    /// disagree on the literal href for the same resource even though both agree on its numeric
    /// `locations.position`, which they derive from reading order alone.
    ///
    /// So: take the locator as-is when its href is in this publication, otherwise find the
    /// position number among this publication's own positions, otherwise give up and start at the
    /// beginning. Handing the navigator an href it does not know is the failure being avoided --
    /// on the website that threw three layers down and left the reader stuck on the cover with no
    /// error, and there is no reason to find out what it does here.
    static func resolve(_ locator: Locator, in publication: Publication) async -> Locator? {
        // Readium's own first, which returns the locator untouched when the href is known and
        // otherwise tries to match on `totalProgression`.
        if let located = await publication.locate(locator) {
            return located
        }

        // `.get()` rather than the toolkit's own `getOrNil()`, which lives in ReadiumInternal and
        // is not part of the published API.
        guard
            let position = locator.locations.position,
            let positions = try? await publication.positions().get()
        else {
            return nil
        }
        return positions.first { $0.locations.position == position }
    }
}
