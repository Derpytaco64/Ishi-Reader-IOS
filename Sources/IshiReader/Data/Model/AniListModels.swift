import Foundation

// Manga-only AniList sync (light novels are out of scope -- see the server's own format_in
// filter). Every type here mirrors a shape from Ishi-Read's api/anilist and api/auth/anilist
// route trees, which do all the actual AniList GraphQL talking. This app never calls
// graphql.anilist.co directly.
//
// The instance-wide client_id/client_secret registration (/api/settings/anilist) is admin-only
// and is omitted along with the admin panel -- see PORT_PLAN.md ("Deliberately out of scope").

/// A nil `url` means the instance has no AniList client_id/secret configured yet.
public struct AniListAuthorizeUrlResponse: Codable, Hashable, Sendable {
    public let url: String?

    public init(url: String? = nil) { self.url = url }

    enum CodingKeys: String, CodingKey { case url }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.optional(.url)
    }
}

public struct AniListExchangeRequest: Codable, Hashable, Sendable {
    public let code: String

    public init(code: String) { self.code = code }
}

public struct AniListExchangeResponse: Codable, Hashable, Sendable {
    public let connected: Bool
    public let anilistUserId: Int?
    public let scoreFormat: String?

    public init(connected: Bool = false, anilistUserId: Int? = nil, scoreFormat: String? = nil) {
        self.connected = connected
        self.anilistUserId = anilistUserId
        self.scoreFormat = scoreFormat
    }

    enum CodingKeys: String, CodingKey { case connected, anilistUserId, scoreFormat }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connected = try container.value(.connected, or: false)
        anilistUserId = try container.optional(.anilistUserId)
        scoreFormat = try container.optional(.scoreFormat)
    }
}

public struct AniListDisconnectResponse: Codable, Hashable, Sendable {
    public let connected: Bool

    public init(connected: Bool = false) { self.connected = connected }

    enum CodingKeys: String, CodingKey { case connected }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connected = try container.value(.connected, or: false)
    }
}

public struct AniListTitle: Codable, Hashable, Sendable {
    public let romaji: String?
    public let english: String?

    public init(romaji: String? = nil, english: String? = nil) {
        self.romaji = romaji
        self.english = english
    }

    enum CodingKeys: String, CodingKey { case romaji, english }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        romaji = try container.optional(.romaji)
        english = try container.optional(.english)
    }

    /// Romaji first, matching how AniList itself labels manga by default.
    public var preferred: String? { romaji ?? english }
}

public struct AniListCoverImage: Codable, Hashable, Sendable {
    public let medium: String?

    public init(medium: String? = nil) { self.medium = medium }

    enum CodingKeys: String, CodingKey { case medium }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        medium = try container.optional(.medium)
    }
}

public struct AniListSearchResult: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public let title: AniListTitle
    public let coverImage: AniListCoverImage?
    public let format: String?
    public let chapters: Int?

    public init(
        id: Int,
        title: AniListTitle,
        coverImage: AniListCoverImage? = nil,
        format: String? = nil,
        chapters: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.coverImage = coverImage
        self.format = format
        self.chapters = chapters
    }

    enum CodingKeys: String, CodingKey { case id, title, coverImage, format, chapters }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        title = try container.decode(AniListTitle.self, forKey: .title)
        coverImage = try container.optional(.coverImage)
        format = try container.optional(.format)
        chapters = try container.optional(.chapters)
    }
}

public struct AniListSearchResponse: Codable, Hashable, Sendable {
    public let results: [AniListSearchResult]

    public init(results: [AniListSearchResult] = []) { self.results = results }

    enum CodingKeys: String, CodingKey { case results }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        results = try container.value(.results, or: [])
    }
}

public struct AniListFuzzyDate: Codable, Hashable, Sendable {
    public let year: Int?
    public let month: Int?
    public let day: Int?

    public init(year: Int? = nil, month: Int? = nil, day: Int? = nil) {
        self.year = year
        self.month = month
        self.day = day
    }

    enum CodingKeys: String, CodingKey { case year, month, day }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        year = try container.optional(.year)
        month = try container.optional(.month)
        day = try container.optional(.day)
    }
}

/// `status` is one of AniList's MediaListStatus values as a plain string -- CURRENT, PLANNING,
/// COMPLETED, DROPPED, PAUSED, REPEATING. `score` follows whatever scoreFormat the AniList
/// account uses (see `PublicUser.anilistScoreFormat`), not a fixed 0-100 scale.
public struct AniListMediaListEntry: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public let status: String
    public let score: Double
    public let progress: Int
    /// AniList calls this `repeat` (how many times the user has re-read the series); renamed here
    /// because `repeat` is a Swift keyword. The CodingKey keeps the wire name.
    public let repeatCount: Int
    public let startedAt: AniListFuzzyDate?
    public let completedAt: AniListFuzzyDate?

    public init(
        id: Int,
        status: String,
        score: Double = 0,
        progress: Int = 0,
        repeatCount: Int = 0,
        startedAt: AniListFuzzyDate? = nil,
        completedAt: AniListFuzzyDate? = nil
    ) {
        self.id = id
        self.status = status
        self.score = score
        self.progress = progress
        self.repeatCount = repeatCount
        self.startedAt = startedAt
        self.completedAt = completedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, status, score, progress
        case repeatCount = "repeat"
        case startedAt, completedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        status = try container.decode(String.self, forKey: .status)
        score = try container.value(.score, or: 0)
        progress = try container.value(.progress, or: 0)
        repeatCount = try container.value(.repeatCount, or: 0)
        startedAt = try container.optional(.startedAt)
        completedAt = try container.optional(.completedAt)
    }
}

public struct AniListMedia: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public let chapters: Int?
    public let title: AniListTitle
    public let coverImage: AniListCoverImage?
    /// Nil until the user has actually added this to their AniList list. The tracking sheet
    /// treats nil as "not yet linked", not as an error.
    public let mediaListEntry: AniListMediaListEntry?

    public init(
        id: Int,
        chapters: Int? = nil,
        title: AniListTitle,
        coverImage: AniListCoverImage? = nil,
        mediaListEntry: AniListMediaListEntry? = nil
    ) {
        self.id = id
        self.chapters = chapters
        self.title = title
        self.coverImage = coverImage
        self.mediaListEntry = mediaListEntry
    }

    enum CodingKeys: String, CodingKey { case id, chapters, title, coverImage, mediaListEntry }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        chapters = try container.optional(.chapters)
        title = try container.decode(AniListTitle.self, forKey: .title)
        coverImage = try container.optional(.coverImage)
        mediaListEntry = try container.optional(.mediaListEntry)
    }
}

public struct AniListMediaEntryResponse: Codable, Hashable, Sendable {
    public let media: AniListMedia

    public init(media: AniListMedia) { self.media = media }
}

public struct AniListSaveEntryResponse: Codable, Hashable, Sendable {
    public let entry: AniListMediaListEntry

    public init(entry: AniListMediaListEntry) { self.entry = entry }
}
