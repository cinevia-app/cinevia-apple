import CineviaControl
import CineviaProtocol
import Foundation
import SwiftUI

// "Watched", "Unwatched" and "Remove from Continue Watching" by hand. The state is the server's progress, so it applies on
// every device. A movie leaves Continue Watching with its position; a series is only hidden here (its watched episodes stay)
// until somebody goes on watching it.

extension ServerConnection {
    /// DELETE /progress/{title}; never played counts as done
    func deleteProgress(_ title: String) async throws {
        guard paired, let c = client else { throw ControlError("no_server", "No paired server.") }
        do { _ = try await c.sendMessage("DELETE", "/progress/\(Self.pathComponent(title))") } catch let f as ControlError where f.status == 404 && !Self.isUnknownPath(f) {}
    }
}

/// Series hidden from Continue Watching: entry -> `changed_at` of its newest state at that time
struct HiddenSeries {
    static let key = "app.continue_watching.hidden"

    @MainActor static func scope(_ server: ServerConnection, profile: String?) -> String { "\(server.key ?? "")|\(profile ?? "")|" }

    /// Pure logic (self-check): hidden until a newer state arrives
    static func isHidden(newest: String?, hiddenAt: String?) -> Bool {
        guard let hiddenAt else { return false }
        return (newest ?? "") <= hiddenAt
    }

    static func newest(_ series: String, list: [PlaybackProgress], catalog: [String: TitleSummary]) -> String? {
        list.filter { catalog[$0.titleId]?.series.map(Series.key) == series }.map { "\($0.changedAt)" }.max()
    }

    static func load(_ d: UserDefaults) -> [String: String] { d.dictionary(forKey: key) as? [String: String] ?? [:] }
}

/// Entries for a menu: long press on an episode or a card, "More" on the detail page.
/// Identifiers `mark_watched`, `mark_unwatched`, `continue_watching_remove`.
struct WatchedMenu: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    let titleID: String
    /// Card in Continue Watching
    var entry: ContinueWatchingList.Entry?

    var body: some View {
        let w = ui.continueWatching
        let watched = w.statuses[titleID]?.watched ?? ui.openTitleStates[titleID]?.snapshot?.watched ?? false
        if watched {
            Button("Mark as Unwatched", systemImage: "circle") { mark(false) }.identifier("mark_unwatched")
        } else {
            Button("Mark as Watched", systemImage: "checkmark.circle") { mark(true) }.identifier("mark_watched")
        }
        if let e = entry ?? w.visible.first(where: { $0.titleID == titleID }) {
            Button("Remove from Continue Watching", systemImage: "minus.circle") {
                Task { await ui.report { try await w.remove(e, ui: ui, server: server) } }
            }
            .identifier("continue_watching_remove")
        }
    }

    private func mark(_ on: Bool) {
        Task { await ui.report { try await ui.continueWatching.setWatched(titleID, on, ui: ui, server: server) } }
    }
}

extension AppUI {
    /// Runs an action of a menu, which has no place of its own for an error
    func report(_ action: () async throws -> Void) async {
        do { try await action(); continueWatching.actionError = nil } catch { continueWatching.actionError = ErrorText.display(error) }
    }
}
