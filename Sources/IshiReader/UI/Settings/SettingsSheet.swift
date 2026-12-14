import SwiftUI

/// Settings.
///
/// Android presents this as a navigation drawer pulled from the logo. A drawer is a Material
/// pattern with no iOS equivalent -- the platform's own apps put this behind a button and present
/// it as a sheet -- so it is a sheet here. Nothing about its contents changes.
///
/// **Scope note.** Android's drawer also carries the "only show downloaded books" toggle and a
/// downloaded-files section, both of which describe local book files that arrive with downloads in
/// Phase 5, and a colour-wheel accent picker that arrives in Phase 8. The accent row here offers
/// the default plus a fixed set of swatches in the meantime, which writes the same
/// `accentColor` string the wheel will.
public struct SettingsSheet: View {

    private let model: SettingsViewModel
    private let user: PublicUser?
    private let avatarURL: URL?
    private let serverURL: String?
    private let downloads: BookDownloadRepository?
    private let migration: MigrateBookDataViewModel?
    private let onSignOut: () -> Void

    @Environment(\.dismiss) private var dismiss

    public init(
        model: SettingsViewModel,
        user: PublicUser?,
        avatarURL: URL? = nil,
        serverURL: String? = nil,
        downloads: BookDownloadRepository? = nil,
        migration: MigrateBookDataViewModel? = nil,
        onSignOut: @escaping () -> Void
    ) {
        self.model = model
        self.user = user
        self.avatarURL = avatarURL
        self.serverURL = serverURL
        self.downloads = downloads
        self.migration = migration
        self.onSignOut = onSignOut
    }

    public var body: some View {
        NavigationStack {
            SettingsList(
                model: model,
                user: user,
                avatarURL: avatarURL,
                serverURL: serverURL,
                downloads: downloads,
                migration: migration,
                onSignOut: onSignOut
            )
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// The list itself, with no presentation of its own, so the screenshot harness can render it.
struct SettingsList: View {

    let model: SettingsViewModel
    let user: PublicUser?
    let avatarURL: URL?
    let serverURL: String?
    /// Nil in previews and the screenshot harness, which have no files to report on.
    var downloads: BookDownloadRepository?
    /// Nil where there is no library to migrate between -- previews, and the harness.
    var migration: MigrateBookDataViewModel?
    let onSignOut: () -> Void

    @State private var isConfirmingSignOut = false
    @State private var isConfirmingDeleteAll = false
    @State private var isMigrating = false
    @State private var storage: StorageUsage?

    private var settings: AppSettings { model.settings }

    var body: some View {
        Form {
            account
            theme
            accent
            covers
            homeShelves
            downloadedFiles
            maintenance
            about
        }
        .task { await refreshStorage() }
        .sheet(isPresented: $isMigrating) {
            if let migration {
                MigrateBookDataSheet(model: migration)
                    .appSettings(settings)
                    .ishiTheme(mode: settings.theme, accentColor: settings.accentColor)
            }
        }
        .confirmationDialog(
            "Sign out?",
            isPresented: $isConfirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive, action: onSignOut)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your reading positions stay on the server. You'll need the server address and your password to sign back in.")
        }
        .confirmationDialog(
            "Delete all downloaded books?",
            isPresented: $isConfirmingDeleteAll,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                Task {
                    await downloads?.deleteAll()
                    await refreshStorage()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The files are downloaded again the next time you open each book. Nothing you have read, highlighted or noted is affected.")
        }
    }

    // MARK: - Downloaded files

    private var downloadedFiles: some View {
        DownloadsSection(storage: storage, onDeleteAll: { isConfirmingDeleteAll = true })
    }

    private func refreshStorage() async {
        storage = await downloads?.storageUsed()
    }

    // MARK: - Account

    @ViewBuilder
    private var account: some View {
        Section {
            HStack(spacing: 12) {
                AvatarCircle(name: user?.displayName ?? "?", url: avatarURL, diameter: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(user?.displayName ?? "Signed in")
                        .font(.body)
                        .foregroundStyle(IshiTheme.onSurface)
                    if let serverURL {
                        Text(serverURL)
                            .font(.caption)
                            .foregroundStyle(IshiTheme.onSurfaceVariant)
                            // The URL is long and the useful end of it is the host, so truncate
                            // the middle rather than the tail.
                            .truncationMode(.middle)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.vertical, 4)

            Button("Sign Out", role: .destructive) { isConfirmingSignOut = true }
        }
    }

    // MARK: - Appearance

    private var theme: some View {
        Section("Theme") {
            Picker("Theme", selection: themeBinding) {
                ForEach(ThemeMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue.capitalized).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var accent: some View {
        Section("Accent color") {
            // The app's own gold is offered as "Default" rather than as another swatch, because
            // it is stored as the *absence* of a choice -- a null `accentColor`, which is what
            // lets the server change the default later.
            Button {
                model.setAccentColor(nil)
            } label: {
                HStack(spacing: 12) {
                    Swatch(color: IshiTheme.defaultAccent, isSelected: settings.accentColor == nil)
                    Text("Default")
                        .font(.body)
                        .foregroundStyle(IshiTheme.onSurface)
                }
            }
            .buttonStyle(.plain)

            FlowLayout(spacing: 10, lineSpacing: 10) {
                ForEach(SettingsList.accentChoices, id: \.self) { hex in
                    Button {
                        model.setAccentColor(hex)
                    } label: {
                        Swatch(
                            color: IshiTheme.accent(hex),
                            isSelected: settings.accentColor?.caseInsensitiveCompare(hex) == .orderedSame
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Accent \(hex)")
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var covers: some View {
        Section("Cover size") {
            Picker("Cover size", selection: coverSizeBinding) {
                ForEach(CoverSize.allCases, id: \.self) { size in
                    Text(size.rawValue.capitalized).tag(size)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    // MARK: - Home shelves

    private var homeShelves: some View {
        Section {
            ForEach(Array(settings.shelfOrder.enumerated()), id: \.element) { index, id in
                HStack(spacing: 8) {
                    Toggle(
                        id.displayName,
                        isOn: Binding(
                            get: { settings.isShelfVisible(id) },
                            set: { model.setShelfVisible(id, $0) }
                        )
                    )
                    .toggleStyle(.switch)

                    Button { model.moveShelf(id, by: -1) } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.plain)
                    .disabled(index == 0)
                    .accessibilityLabel("Move \(id.displayName) up")

                    Button { model.moveShelf(id, by: 1) } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(.plain)
                    .disabled(index == settings.shelfOrder.count - 1)
                    .accessibilityLabel("Move \(id.displayName) down")
                }
            }
        } header: {
            Text("Home shelves")
        } footer: {
            Text("Shown in this order on Home. These follow your account, not this device.")
        }
    }

    // MARK: - Maintenance

    /// One entry, and only when there is something behind it. Android keeps this in the user
    /// menu; here it belongs with the other things that are done rarely and deliberately.
    @ViewBuilder
    private var maintenance: some View {
        if migration != nil {
            Section {
                Button("Migrate Book Data\u{2026}") { isMigrating = true }
            } footer: {
                Text("Moves one book's progress and annotations onto another entry \u{2014} for when editing a book's metadata made the library list it twice.")
            }
        }
    }

    // MARK: - About

    private var about: some View {
        Section("About") {
            LabeledContent("Version", value: "\(AppInfo.version) (\(AppInfo.build))")
            // Stated because there is no other way to tell a stale SideStore install from a fresh
            // one on a device with no debugger attached.
            LabeledContent("Bundle", value: AppInfo.bundleIdentifier)
            LabeledContent("System", value: AppInfo.systemVersion)
        }
    }

    // MARK: - Bindings

    private var themeBinding: Binding<ThemeMode> {
        Binding(get: { settings.theme }, set: { model.setTheme($0) })
    }

    private var coverSizeBinding: Binding<CoverSize> {
        Binding(get: { settings.coverSize }, set: { model.setCoverSize($0) })
    }

    /// A spread wide enough to be worth having, dark and light, so the luminance-picked label
    /// colour on an accented button is exercised both ways. Stored as "#RRGGBB" strings, which is
    /// exactly what Phase 8's colour wheel will write.
    static let accentChoices = [
        "#D4AF37", "#E8B4BC", "#C96F4A", "#B5553D",
        "#8E7CC3", "#4C7DF0", "#3FA7A0", "#4C9A5A",
        "#9AA832", "#E8F0A0", "#A0A4AE", "#6E6E78",
    ]
}

/// One accent choice. The tick is drawn in a colour picked by luminance, for the same reason an
/// accented button's label is: a swatch can be any colour the user likes.
private struct Swatch: View {
    let color: Color
    let isSelected: Bool

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 32, height: 32)
            .overlay {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(color.isLight ? .black : .white)
                }
            }
            .overlay {
                Circle().stroke(IshiTheme.outline, lineWidth: isSelected ? 2 : 0.5)
            }
    }
}

#if DEBUG
#Preview("Settings") {
    SettingsList(
        model: .preview(),
        user: LoginViewModel.previewUsers.first,
        avatarURL: nil,
        serverURL: "https://ishi.example.test",
        onSignOut: {}
    )
}
#endif

/// Both halves of what is per *device* rather than per account: which books are on this one, and
/// what they cost. Android keeps the same two together at the bottom of its drawer.
///
/// Its own view, for the same reason `SettingsList` is one: this section sits below five others,
/// and the harness renders a single screen rather than a scrolled page -- so a section at the
/// bottom of a long form is a section no picture of this app can ever show. Pulled out, it can be
/// rendered on its own.
struct DownloadsSection: View {

    let storage: StorageUsage?
    let onDeleteAll: () -> Void

    @Environment(\.bookAvailability) private var availability

    var body: some View {
        Section {
            Toggle(
                "Only downloaded books",
                isOn: Binding(
                    get: { availability.showDownloadedOnly },
                    set: { availability.showDownloadedOnly = $0 }
                )
            )
            .toggleStyle(.switch)

            if let storage, !storage.isEmpty {
                LabeledContent("On this device", value: summary(storage))
                Button("Delete All Downloaded Files", role: .destructive, action: onDeleteAll)
            } else {
                LabeledContent("On this device", value: "No downloaded books")
            }
        } header: {
            Text("Downloads")
        } footer: {
            Text("For this device only \u{2014} which books are downloaded differs from one device to the next.")
        }
    }

    private func summary(_ storage: StorageUsage) -> String {
        let books = storage.fileCount == 1 ? "1 book" : "\(storage.fileCount) books"
        return "\(books) \u{00B7} \(storage.formatted)"
    }
}
