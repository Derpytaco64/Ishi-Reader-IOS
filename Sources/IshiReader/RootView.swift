import SwiftUI

/// Phase 0 placeholder. Its only job is to prove the pipeline end to end: that CI generated a
/// project, compiled it, produced an unsigned IPA, and that SideStore installed and launched it.
/// It reports what was built so a stale install is immediately obvious. Phase 2 replaces this with
/// the real login screen and tab shell.
struct RootView: View {
    var body: some View {
        ZStack {
            IshiTheme.surface.ignoresSafeArea()

            VStack(spacing: 28) {
                VStack(spacing: 10) {
                    Image(systemName: "book.closed.fill")
                        .font(.system(size: 52, weight: .light))
                        .foregroundStyle(IshiTheme.defaultAccent)

                    Text("Ishi Reader")
                        .font(.system(size: 30, weight: .semibold, design: .serif))
                        .foregroundStyle(.white)

                    Text("Phase 0 — pipeline proof")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(IshiTheme.defaultAccent.opacity(0.9))
                }

                VStack(spacing: 0) {
                    factRow("Version", "\(AppInfo.version) (\(AppInfo.build))")
                    divider
                    factRow("Bundle", AppInfo.bundleIdentifier)
                    divider
                    factRow("System", AppInfo.systemVersion)
                    divider
                    factRow("Device", AppInfo.deviceIdentifier)
                    divider
                    factRow("Running on", AppInfo.isPhysicalDevice ? "Hardware" : "Simulator")
                }
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(.white.opacity(0.08), lineWidth: 1)
                )

                Text("No server connection yet — the API layer lands in Phase 1.")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 28)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(.white.opacity(0.07))
            .frame(height: 1)
    }

    private func factRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.5))
            Spacer(minLength: 16)
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.9))
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

#Preview {
    RootView()
}
