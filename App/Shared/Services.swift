import Combine
import Foundation
import Observation
import SwiftUI

/// Optional services: Feedback & Support only if the feedback package is built in (the App Store targets build without).
/// No own updater and no license: Cinevia is an up-front purchase in the App Store (task Engine 55).
/// The state can be read via control (`get_settings`, keys `services.*`).
@MainActor
@Observable
final class Services {
    /// macOS: "Feedback & Support" sheet on the main window (from the Help menu and the settings)
    var isFeedbackOpen = false
    /// Diagnostics attachment as the preview shows it (nil: checkbox off or form closed); goes along after sending
    var attachment: String?
    /// Result of the last attachment (sent, failed, no_ticket), for control and log
    private(set) var attachmentResult: String?
    @ObservationIgnored private var attachmentOnSend: String?
    @ObservationIgnored private var subscription: AnyCancellable?


    init() {
    }


    /// Feedback & Support exists in this edition (macOS, iOS; not tvOS)
    static var isFeedbackAvailable: Bool {
        false
    }

    /// At launch: fetch replies, update at most once a day. Not on test launches (UI tests, control test mode), so
    /// that no updater window lies over the UI under test.
    func start() {
        let test = ["-server-token", "-without-server", "-control-port", "-control-token"].contains(where: LaunchArguments.isSet)
        guard !test else { return }
    }

}

/// "Feedback & Support" row for the settings (iOS) or the button that opens the sheet (macOS)
struct FeedbackRow: View {
    @Environment(Services.self) private var services
    @Environment(AppUI.self) private var ui

    var body: some View {
    }
}

#if os(macOS)
/// "Feedback & Support" sheet on the main window and the menu items (Help menu)
struct ServicesSheets: ViewModifier {
    @Bindable var services: Services

    func body(content: Content) -> some View {
        content
    }
}

struct ServicesCommands: Commands {
    let services: Services

    var body: some Commands {
        CommandGroup(replacing: .help) {
            if Services.isFeedbackAvailable {
                // No keyboard shortcut: Cmd-? belongs to the Help search (docs of the feedback package)
                Button("Feedback & Support…") { services.isFeedbackOpen = true }
            }
        }
    }
}
#endif
