import Foundation

// Ports Models.kt's auth DTOs. Every timestamp here is a `Double`, not an integer, even where
// Kotlin declares `Long` -- see IshiJSON's comment. The server mints them with JavaScript's
// `Date.now()`, which is integral today, but a `Double` costs nothing (epoch milliseconds are
// ~1.7e12, far inside the 2^53 exactly-representable range) and cannot be the thing that stops a
// user logging in.

public struct LoginRequest: Codable, Hashable, Sendable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

public struct LoginResponse: Codable, Hashable, Sendable {
    public let ok: Bool?
    public let error: String?
    /// Epoch milliseconds the lockout expires at, present only after too many failed attempts.
    public let lockedUntil: Double?
    public let needsPasswordSetup: Bool?
    public let userId: String?

    public init(
        ok: Bool? = nil,
        error: String? = nil,
        lockedUntil: Double? = nil,
        needsPasswordSetup: Bool? = nil,
        userId: String? = nil
    ) {
        self.ok = ok
        self.error = error
        self.lockedUntil = lockedUntil
        self.needsPasswordSetup = needsPasswordSetup
        self.userId = userId
    }
}

public struct PublicUser: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let username: String
    public let name: String?
    public let isAdmin: Bool
    public let avatarUrl: String?
    public let needsPasswordSetup: Bool
    public let anilistConnected: Bool
    /// AniList's own score format for this user (POINT_100 / POINT_10_DECIMAL / POINT_10 /
    /// POINT_5 / POINT_3), fetched once at connect time -- nil while disconnected. Drives how the
    /// tracking sheet's score input is bounded and labelled.
    public let anilistScoreFormat: String?

    public init(
        id: String,
        username: String,
        name: String? = nil,
        isAdmin: Bool = false,
        avatarUrl: String? = nil,
        needsPasswordSetup: Bool = false,
        anilistConnected: Bool = false,
        anilistScoreFormat: String? = nil
    ) {
        self.id = id
        self.username = username
        self.name = name
        self.isAdmin = isAdmin
        self.avatarUrl = avatarUrl
        self.needsPasswordSetup = needsPasswordSetup
        self.anilistConnected = anilistConnected
        self.anilistScoreFormat = anilistScoreFormat
    }

    enum CodingKeys: String, CodingKey {
        case id, username, name, isAdmin, avatarUrl, needsPasswordSetup
        case anilistConnected, anilistScoreFormat
    }

    // Hand-written because /api/auth/users deliberately strips isAdmin, needsPasswordSetup and
    // anilistConnected before anyone is signed in -- the login picker's very first request would
    // fail `keyNotFound` on a synthesised decoder. See Tests/Fixtures/auth_users.json.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        username = try container.decode(String.self, forKey: .username)
        name = try container.optional(.name)
        isAdmin = try container.value(.isAdmin, or: false)
        avatarUrl = try container.optional(.avatarUrl)
        needsPasswordSetup = try container.value(.needsPasswordSetup, or: false)
        anilistConnected = try container.value(.anilistConnected, or: false)
        anilistScoreFormat = try container.optional(.anilistScoreFormat)
    }

    /// What the UI shows: the display name when one is set, the username otherwise.
    public var displayName: String {
        guard let name, !name.isEmpty else { return username }
        return name
    }
}

public struct MeResponse: Codable, Hashable, Sendable {
    public let user: PublicUser?

    public init(user: PublicUser? = nil) { self.user = user }

    enum CodingKeys: String, CodingKey { case user }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        user = try container.optional(.user)
    }
}

/// The trimmed, unauthenticated user summary the login picker fetches -- see /api/auth/users,
/// which strips isAdmin/needsPasswordSetup before any session exists.
public struct PublicUsersResponse: Codable, Hashable, Sendable {
    public let users: [PublicUser]

    public init(users: [PublicUser] = []) { self.users = users }

    enum CodingKeys: String, CodingKey { case users }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        users = try container.value(.users, or: [])
    }
}

public struct SetupPasswordRequest: Codable, Hashable, Sendable {
    public let userId: String
    public let password: String

    public init(userId: String, password: String) {
        self.userId = userId
        self.password = password
    }
}

/// `image` is a data URL -- "data:image/png;base64,..." -- mirroring the website's client-side
/// FileReader.readAsDataURL, since /api/auth/avatar expects the same JSON shape either way.
public struct AvatarUploadRequest: Codable, Hashable, Sendable {
    public let image: String

    public init(image: String) { self.image = image }
}

public struct AvatarUploadResponse: Codable, Hashable, Sendable {
    public let avatarUrl: String?

    public init(avatarUrl: String? = nil) { self.avatarUrl = avatarUrl }

    enum CodingKeys: String, CodingKey { case avatarUrl }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        avatarUrl = try container.optional(.avatarUrl)
    }
}

/// Self-service display-name change only -- username changes stay admin-only.
public struct UpdateProfileRequest: Codable, Hashable, Sendable {
    public let name: String

    public init(name: String) { self.name = name }
}

public struct UpdateProfileResponse: Codable, Hashable, Sendable {
    public let user: PublicUser?

    public init(user: PublicUser? = nil) { self.user = user }

    enum CodingKeys: String, CodingKey { case user }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        user = try container.optional(.user)
    }
}

public struct ChangePasswordRequest: Codable, Hashable, Sendable {
    public let currentPassword: String
    public let newPassword: String

    public init(currentPassword: String, newPassword: String) {
        self.currentPassword = currentPassword
        self.newPassword = newPassword
    }
}

public struct ChangePasswordResponse: Codable, Hashable, Sendable {
    public let ok: Bool

    public init(ok: Bool = false) { self.ok = ok }

    enum CodingKeys: String, CodingKey { case ok }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.value(.ok, or: false)
    }
}

/// Every error body the server returns shares this shape, whatever the route.
public struct APIErrorBody: Codable, Hashable, Sendable {
    public let error: String?

    public init(error: String? = nil) { self.error = error }

    enum CodingKeys: String, CodingKey { case error }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        error = try container.optional(.error)
    }
}

/// Instance-wide login-screen appearance, readable without a session so the login screen can
/// theme itself before anyone signs in. The rest of /api/settings is admin-only and is omitted
/// along with the admin panel -- see PORT_PLAN.md ("Deliberately out of scope").
public struct LoginAccentColorField: Codable, Hashable, Sendable {
    public let loginAccentColor: String

    public init(loginAccentColor: String = "#2f6fed") { self.loginAccentColor = loginAccentColor }

    enum CodingKeys: String, CodingKey { case loginAccentColor }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        loginAccentColor = try container.value(.loginAccentColor, or: "#2f6fed")
    }
}

public struct LoginThemeModeField: Codable, Hashable, Sendable {
    public let loginThemeMode: String

    public init(loginThemeMode: String = "dark") { self.loginThemeMode = loginThemeMode }

    enum CodingKeys: String, CodingKey { case loginThemeMode }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        loginThemeMode = try container.value(.loginThemeMode, or: "dark")
    }
}
