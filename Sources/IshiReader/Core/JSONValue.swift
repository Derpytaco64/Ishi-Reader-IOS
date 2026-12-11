import Foundation

/// A lossless stand-in for kotlinx.serialization's `JsonElement`.
///
/// Three fields on the wire are deliberately *not* modelled as structs -- `locator`,
/// `libraryPrefs`, and the AniList list-entry patch body. The Ishi-Read server stores whatever
/// JSON the writing client hands it (see `listStore.ts`, which validates nothing beyond the
/// presence of a string `id`), and the website writes keys this client has never heard of.
/// Decoding those into a strict struct and writing them back would silently drop every unknown
/// key -- for a reading position that means corrupting the user's place in the book the next time
/// they open it on the website.
///
/// So anything opaque round-trips through this type instead. It is the iOS counterpart of the
/// decision recorded in `Models.kt`'s `PositionResponse` comment.
///
/// Integers are kept distinct from doubles so a `position: 42` does not come back as `42.0`.
/// JSON has no such distinction semantically, but preserving it keeps diffs of server-side data
/// readable. Object key order is *not* preserved (Swift dictionaries are unordered, unlike
/// kotlinx's `LinkedHashMap`-backed `JsonObject`); JSON attaches no meaning to key order, and no
/// consumer here depends on it.
public enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

// MARK: - Codable

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        // Order matters. `Bool` must be tried before `Int`, because some Foundation JSON backends
        // will happily hand back `1` when asked to decode an integer from `true`, which would
        // rewrite a boolean as a number on the way out. `Int` before `Double` so whole numbers stay
        // whole; a fractional or out-of-Int64-range number fails that attempt and lands on
        // `Double`, which is what keeps a timestamp like 1765000222000.789 intact.
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            self = .double(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Value is not representable as JSON"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

// MARK: - Reading values back out

public extension JSONValue {
    /// Member of an object, or nil for any other case -- so `locator["locations"]?["position"]`
    /// reads straight through without unwrapping at every level.
    subscript(key: String) -> JSONValue? {
        guard case .object(let object) = self else { return nil }
        return object[key]
    }

    subscript(index: Int) -> JSONValue? {
        guard case .array(let array) = self, array.indices.contains(index) else { return nil }
        return array[index]
    }

    /// Numbers only, with `.int` widened -- JSON draws no line between `0` and `0.0`, and the
    /// server writes whichever its own JSON encoder felt like. Callers reading a progression
    /// fraction must accept both.
    var doubleValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int(exactly: value.rounded())
        default: return nil
        }
    }

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    var arrayValue: [JSONValue]? {
        guard case .array(let value) = self else { return nil }
        return value
    }

    var objectValue: [String: JSONValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }
}

// MARK: - Literals

// Purely so tests and patch bodies can be written as literals rather than nested enum cases.
extension JSONValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .int(value) }
}

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .double(value) }
}

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }
}
