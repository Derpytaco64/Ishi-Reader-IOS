import XCTest
import SwiftUI
@testable import IshiReader

/// The settings sheet, which on Android is a navigation drawer. It is the densest form in the app
/// -- two segmented pickers, a wrapping grid of colour swatches, four shelf rows each with a
/// switch and two arrows, and an about section -- and almost all of it is judged by eye: whether
/// the swatch grid wraps evenly, whether the selected swatch's tick is legible on both a light and
/// a dark colour, and whether the shelf rows' arrows stay reachable beside a switch.
@MainActor
final class SettingsScreenshots: XCTestCase {

    private func capture(
        _ settings: AppSettings,
        named name: String,
        user: PublicUser? = LoginViewModel.previewUsers.first,
        serverURL: String? = "https://ishi.example.test",
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            NavigationStack {
                SettingsList(
                    model: .preview(settings),
                    user: user,
                    avatarURL: nil,
                    serverURL: serverURL,
                    onSignOut: {}
                )
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .appSettings(settings)
                .ishiTheme(mode: settings.theme, accentColor: settings.accentColor)
            },
            named: name,
            devices: devices
        )
    }

    func testDefaults() throws {
        try capture(
            AppSettings(),
            named: "Settings-1-Defaults",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// A custom accent, which has to reach the tint of every control on this very sheet -- the
    /// switches and the segmented pickers included.
    func testACustomAccent() throws {
        var settings = AppSettings()
        settings.accentColor = "#4C7DF0"
        settings.coverSize = .large
        try capture(settings, named: "Settings-2-Custom-Accent")
    }

    /// A light accent is the case where a tick drawn in white would vanish, so the swatch picks
    /// its tick colour by luminance.
    func testALightAccentKeepsItsTickLegible() throws {
        var settings = AppSettings()
        settings.accentColor = "#E8F0A0"
        try capture(settings, named: "Settings-3-Light-Accent")
    }

    /// Reordered and partly hidden shelves: the first row's up arrow and the last row's down
    /// arrow have to read as unavailable rather than merely doing nothing.
    func testReorderedAndHiddenShelves() throws {
        var settings = AppSettings()
        settings.shelfOrder = [.myLibrary, .continueReading, .recentlyAdded, .lastSeriesRead]
        settings.shelfVisibility = [.recentlyAdded: false, .lastSeriesRead: false]
        try capture(settings, named: "Settings-4-Shelves", devices: [.phone, .phoneSmall])
    }

    /// The theme is a stored preference rather than the device's, so both explicit choices need
    /// looking at -- a light-mode user on a dark phone is a real case here.
    func testExplicitLightTheme() throws {
        var settings = AppSettings()
        settings.theme = .light
        try capture(settings, named: "Settings-5-Light-Theme")
    }

    func testExplicitDarkTheme() throws {
        var settings = AppSettings()
        settings.theme = .dark
        try capture(settings, named: "Settings-6-Dark-Theme")
    }

    /// A long server URL and a long display name, which is what the account row actually has to
    /// survive -- a self-hosted address is rarely short.
    func testALongAccountRow() throws {
        let user = PublicUser(
            id: "u1",
            username: "a-fairly-long-username",
            name: "A Display Name That Keeps Going",
            avatarUrl: nil
        )
        try capture(
            AppSettings(),
            named: "Settings-7-Long-Account",
            user: user,
            serverURL: "https://books.a-rather-long-subdomain.example-hostname.test:15080",
            devices: [.phoneSmall]
        )
    }

    /// No signed-in user resolved yet -- offline, on a cold launch. The sheet still has to be
    /// usable rather than showing a blank row where the account is.
    func testNoUserResolved() throws {
        try capture(AppSettings(), named: "Settings-8-No-User", user: nil, serverURL: nil)
    }

    /// The downloads section, rendered on its own.
    ///
    /// Not through the whole sheet: it is the sixth section of six, the harness renders one
    /// screen rather than a scrolled page, and the first capture of it through `SettingsList`
    /// showed the account row and four sections of nothing to do with downloads. Same fault as
    /// Phase 4's detail section, and the same fix as `SettingsList` itself -- the part that has
    /// to be looked at is a view of its own.
    private func captureSection(
        storage: StorageUsage?,
        showDownloadedOnly: Bool,
        named name: String
    ) throws {
        let settings = AppSettings()
        try ScreenshotHarness.capture(
            NavigationStack {
                Form {
                    DownloadsSection(storage: storage, onDeleteAll: {})
                }
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .appSettings(settings)
                .bookAvailability(
                    BookAvailability(downloaded: [], showDownloadedOnly: showDownloadedOnly)
                )
                .ishiTheme(mode: settings.theme, accentColor: settings.accentColor)
            },
            named: name,
            devices: [.phone, .phoneSmall]
        )
    }

    /// Books on the device: the switch, what they cost, and a destructive action that has to read
    /// as destructive without shouting.
    func testTheDownloadsSectionWithBooksOnTheDevice() throws {
        try captureSection(
            storage: StorageUsage(fileCount: 12, bytes: 1_480_000_000),
            showDownloadedOnly: true,
            named: "Settings-9-Downloads"
        )
    }

    /// And with none, which is every install until the first book is opened. The row still says
    /// something rather than leaving the section looking broken -- and the switch is off, which
    /// is the only honest state when there is nothing to filter down to.
    func testTheDownloadsSectionWithNothingDownloaded() throws {
        try captureSection(storage: nil, showDownloadedOnly: false, named: "Settings-10-No-Downloads")
    }

    /// One book, because "1 books" is the kind of thing that survives every review but the one
    /// that happens to have a single file on disk.
    func testTheDownloadsSectionWithASingleBook() throws {
        try captureSection(
            storage: StorageUsage(fileCount: 1, bytes: 2_300_000),
            showDownloadedOnly: false,
            named: "Settings-11-One-Download"
        )
    }
}
