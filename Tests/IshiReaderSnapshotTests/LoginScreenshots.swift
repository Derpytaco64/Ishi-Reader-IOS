import XCTest
import SwiftUI
@testable import IshiReader

/// One screenshot per login stage, in both appearances and on three screen sizes.
///
/// With no Mac there is no Simulator to look at and no preview canvas, so the uploaded artifact
/// is the only way to see whether this screen is actually usable -- whether the account grid wraps
/// sensibly on a small phone, whether the error text fits, whether the iPad layout is a sea of
/// empty space. Reviewing it is the "look at it before calling it done" step.
///
/// The models come from `LoginViewModel.preview`, a debug-only factory on the real type, so these
/// render the same view with the same model that ships rather than a parallel fake that could
/// drift from it.
@MainActor
final class LoginScreenshots: XCTestCase {

    private func capture(
        _ model: LoginViewModel,
        named name: String,
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            LoginScreen(model: model) { _ in },
            named: name,
            devices: devices
        )
    }

    func testServerStage() throws {
        try capture(
            .preview(stage: .server, serverURL: ""),
            named: "Login-1-Server",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// The error path matters as much as the happy one: a self-hosted app's first experience is
    /// often a typo'd address.
    func testServerStageWithAnError() throws {
        try capture(
            .preview(
                stage: .server,
                connectError: "Couldn't reach the server.",
                serverURL: "reader.exampl"
            ),
            named: "Login-2-Server-Error"
        )
    }

    /// Five accounts is what a family instance looks like. Checked on all three sizes because
    /// this is the one adaptive grid in the flow.
    func testAccountPicker() throws {
        try capture(
            .preview(stage: .pick, users: LoginViewModel.previewUsers),
            named: "Login-3-Picker",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    func testAccountPickerWithASingleAccount() throws {
        try capture(
            .preview(stage: .pick, users: Array(LoginViewModel.previewUsers.prefix(1))),
            named: "Login-4-Picker-One"
        )
    }

    func testPasswordStage() throws {
        try capture(
            .preview(stage: .password, selectedUser: LoginViewModel.previewUsers.first),
            named: "Login-5-Password",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// A lockout shows two lines of error, which is the tightest the layout ever gets.
    func testPasswordStageLockedOut() throws {
        try capture(
            .preview(
                stage: .password,
                selectedUser: LoginViewModel.previewUsers.first,
                error: "Account locked due to too many failed attempts.",
                lockedUntil: Date().addingTimeInterval(900).timeIntervalSince1970 * 1000
            ),
            named: "Login-6-Password-Locked"
        )
    }

    func testFirstTimePasswordSetup() throws {
        try capture(
            .preview(
                stage: .setup,
                selectedUser: LoginViewModel.previewUsers.first,
                error: "Passwords don't match"
            ),
            named: "Login-7-Setup",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// A server-set accent, to confirm the instance's own colour reaches the login screen and
    /// that the button label stays readable on it. This is the case a hardcoded black label would
    /// have broken.
    func testServerSuppliedAccentColour() throws {
        try capture(
            .preview(
                stage: .pick,
                users: LoginViewModel.previewUsers,
                accentColor: "#2f6fed",
                themeMode: .light
            ),
            named: "Login-8-Instance-Accent"
        )
    }
}
