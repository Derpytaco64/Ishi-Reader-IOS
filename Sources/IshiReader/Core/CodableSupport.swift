import Foundation

/// Bridges the single biggest mechanical difference between kotlinx.serialization and Swift's
/// `Codable`.
///
/// Every DTO in the Android client leans on constructor defaults: `val isAdmin: Boolean = false`
/// decodes fine when the server omits the key, because kotlinx falls back to the default.
/// Swift's synthesised `Codable` does not -- an absent key for a non-optional property throws
/// `keyNotFound`. And the server really does omit keys: `/api/auth/users` strips `isAdmin`,
/// `needsPasswordSetup` and `anilistConnected` before anyone is signed in (see
/// `Tests/Fixtures/auth_users.json`), so a synthesised decoder would fail on the very first
/// request the app makes.
///
/// Hence every model with a defaulted property hand-writes `init(from:)` over these two helpers.
/// `encode(to:)` stays synthesised -- it is the explicit `CodingKeys` enum that both sides share,
/// so a key can't drift between the two directions.
extension KeyedDecodingContainer {
    /// Absent *or* explicitly null -> `fallback`.
    ///
    /// Deliberately more forgiving than Kotlin here: kotlinx throws on an explicit
    /// `"isAdmin": null` for a non-nullable property, whereas this treats it as the default. A
    /// null where a bool was expected is a server bug, and crashing a reading app over it helps
    /// nobody.
    func value<T: Decodable>(_ key: Key, or fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }

    /// Absent and explicitly null are both `nil`, matching a Kotlin nullable with a null default.
    func optional<T: Decodable>(_ key: Key) throws -> T? {
        try decodeIfPresent(T.self, forKey: key)
    }
}

/// The single JSON coder every API call goes through.
///
/// No `dateDecodingStrategy`: nothing on this wire is a `Date`. Every timestamp Ishi-Read stores
/// is a *fractional* epoch-millisecond `Double` -- `Date.now().getTime()` on the website, so
/// values like `1765000222000.789` turn up in real stored data. Decoding those as `Int` throws,
/// and Foundation's default `.deferredToDate` strategy expects epoch *seconds*, which would place
/// every book 55,000 years in the future. They stay `Double` end to end and are only converted
/// for display.
public enum IshiJSON {
    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        // No .convertFromSnakeCase: the server speaks camelCase already.
        return decoder
    }()

    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        // Sorted keys so a request body is byte-reproducible, which is what lets the request
        // tests assert on exact JSON rather than re-parsing their own output.
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder.encode(value)
    }

    /// Any `Encodable` as a `JSONValue`, for the places that hold opaque JSON rather than a typed
    /// model -- the library-prefs blob and its patch bodies, where a typed value has to be folded
    /// into an object this client must not otherwise disturb.
    public static func value<T: Encodable>(_ value: T) throws -> JSONValue {
        try decode(JSONValue.self, from: encode(value))
    }
}
