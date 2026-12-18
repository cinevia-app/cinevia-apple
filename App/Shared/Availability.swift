import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// Unavailable titles (server: `available: false` with `available_reason`, list 22 item 6): reason in tile,
// detail page and control, a clear message instead of 404 on playback, view "Not playable" in the settings
// (`GET /title?available=false`). The server keeps a moved title with its identifier, progress and
// watchlist; the app does not retry anything on its own (openapi `available_reason`).

enum Availability {
    /// Values of `available_reason` (CineviaProtocol `TitleSummary.availableReasons`)
    static let reasons = TitleSummary.availableReasons

    /// Sentence for the detail page, the message on playback and the "Not playable" view
    static func text(_ reason: String?) -> String {
        switch reason {
        case "disc_image_missing": String(localized: "Disc image is gone, progress is kept")
        case "being_copied": String(localized: "Being copied, try again later")
        case "source_unreachable": String(localized: "Source not reachable")
        default: String(localized: "Not reachable")
        }
    }

    /// Short form for the tile (little space below the poster)
    static func short(_ reason: String?) -> String {
        switch reason {
        case "disc_image_missing": String(localized: "Image missing")
        case "being_copied": String(localized: "Being copied")
        case "source_unreachable": String(localized: "Source offline")
        default: String(localized: "Not reachable")
        }
    }

    static func symbol(_ reason: String?) -> String {
        switch reason {
        case "disc_image_missing": "externaldrive.badge.questionmark"
        case "being_copied": "doc.on.doc"
        default: "externaldrive.badge.xmark"
        }
    }

    /// Reason per title from all lists read (title pages, episodes, "Not playable"); the detail page
    /// (`GET /title/{id}`) names none, only `reachable` per storage location. Available titles drop out.
    @MainActor private(set) static var known: [String: String] = [:]

    @MainActor static func remember(_ title: [TitleSummary]) {
        for t in title {
            if t.available { known[t.id] = nil } else { known[t.id] = t.availableReason ?? "" }
        }
    }

    @MainActor static func forget() { known = [:] }

    /// Reload reasons (`GET /title?available=false`, one page of 100), e.g. for a directly opened detail page
    @MainActor static func reloadReasons(_ server: ServerConnection) async {
        guard let c = server.client else { return }
        let query = [URLQueryItem(name: "available", value: "false"), URLQueryItem(name: "limit", value: "100")]
        guard let e = try? await c.json(SearchResult.self, "GET", "/titles", query: query) else { return }
        remember(e.items.filter { !$0.available })
    }

    /// Complete list `?available=false` (without a further page): whoever is no longer in it is back
    @MainActor static func replace(_ notAvailable: [TitleSummary]) {
        known = Dictionary(notAvailable.map { ($0.id, $0.availableReason ?? "") }) { a, _ in a }
    }

    /// Unavailable according to the last list: reason ("" = without reason), otherwise nil
    @MainActor static func reason(_ id: String) -> String? { known[id] }

    /// Detail page: no storage location of any version reachable (fresh from the server) or unavailable according to
    /// the most recent list. The page's short form (`short`) is as old as the library; every list goes through `remember`, so
    /// the cache applies. An `disc_image_missing`/`source_unreachable` no longer counts if the title now has
    /// reachable locations (file back); `being_copied` cannot be seen from the locations, it stays until the next list.
    /// Returns: nil = playable, otherwise the reason ("" = unknown)
    @MainActor static func reason(title: Title?, short: TitleSummary?) -> String? {
        let fromList = reason(short?.id ?? title?.id ?? "")
        guard let t = title else { return fromList }
        let reachable = t.variants.contains { $0.locations.contains(where: \.reachable) }
        if !reachable, !t.variants.isEmpty { return fromList ?? "" }
        return fromList == "being_copied" ? fromList : nil
    }

    /// Error when negotiating a title that is unavailable according to the list: the same clear message as on the
    /// detail page (code `title_unavailable`, 409) instead of "no version fits" or a 404
    @MainActor static func message(_ failure: Error, title: String) -> Error {
        guard let g = reason(title), let f = failure as? ControlError,
              ["format_not_available", "not_found", "file_unreadable", "source_unreachable"].contains(f.code) else { return failure }
        return notAvailable(title: title, reason: g)
    }

    static func notAvailable(title: String, reason: String) -> ControlError {
        ControlError("title_unavailable", "\(title) is not playable: \(reason.isEmpty ? "no storage location reachable" : reason).",
                     status: 409, display: text(reason.isEmpty ? nil : reason))
    }

    /// Engine error while reading from the server: 404 with `file_missing` (image moved) or without a storage location.
    /// The engine does not retry a 404; the UI shows the sentence for the reason.
    static func playbackError(_ message: String) -> String? {
        if message.contains("file_missing") { return text("disc_image_missing") }
        if message.contains("source_unreachable") { return text("source_unreachable") }
        if message.contains("HTTP 404") { return String(localized: "The file is no longer on the server.") }
        return nil
    }
}

/// Settings > Not playable: titles with `available: false` (`GET /title?available=false`) with count and reason.
/// Servers without the filter return all titles; then only the unavailable ones remain (`total` unknown).
@Observable @MainActor
final class UnplayableStore {
    enum Status: String { case unknown, present, failure }
    private(set) var snapshot = Status.unknown
    private(set) var items: [TitleSummary] = []
    /// Count according to the server (`total`), otherwise the loaded ones
    private(set) var count: Int?
    private(set) var next: Cursor?
    private(set) var message: String?
    /// Server knows `?available=` (only unavailable ones came back)
    private(set) var isFilterKnown = true
    var open = false
    static let page = 100

    func load(_ server: ServerConnection, new: Bool = true) async {
        guard server.paired, let c = server.client else { empty(); return }
        if !new, next == nil { return }
        do {
            var query = [URLQueryItem(name: "available", value: "false"), URLQueryItem(name: "limit", value: String(Self.page)),
                           ServerConnection.languageParameter]
            if !new, let w = next { query.append(URLQueryItem(name: "after", value: w)) }
            let e = try await c.json(SearchResult.self, "GET", "/titles", query: query)
            Availability.remember(e.items)
            let matching = e.items.filter { !$0.available }
            isFilterKnown = matching.count == e.items.count
            if new, isFilterKnown, e.next == nil { Availability.replace(matching) }
            items = new ? matching : items + matching.filter { p in !items.contains { $0.id == p.id } }
            next = e.next
            count = isFilterKnown ? (e.total ?? items.count) : (e.next == nil ? items.count : nil)
            snapshot = .present
            message = nil
        } catch {
            snapshot = .failure
            message = ErrorText.display(error)
        }
    }

    func empty() {
        snapshot = .unknown
        items = []
        count = nil
        next = nil
        message = nil
    }

    /// Count per reason (for the heading and the control)
    var perReason: [(reason: String, count: Int)] {
        var z: [String: Int] = [:]
        for t in items { z[t.availableReason ?? "", default: 0] += 1 }
        return z.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// For the control (`list_unavailable`)
    func json(_ approval: AgeRating) -> JSONValue {
        let visible = items.filter { approval.visible($0.id) }
        var o: [String: JSONValue] = [
            "snapshot": .text(snapshot.rawValue),
            "count": count.map { .whole($0) } ?? .null,
            "filter": .bool(isFilterKnown),
            "further": .bool(next != nil),
            "per_reason": .object(Dictionary(uniqueKeysWithValues: perReason.map { ($0.reason.isEmpty ? "unknown" : $0.reason, JSONValue.whole($0.count)) })),
            "items": .list(visible.map { t in
                var e: [String: JSONValue] = ["title_id": .text(t.id), "title": .text(TasksView.name(t)),
                                             "reason": t.availableReason.map { .text($0) } ?? .null,
                                             "text": .text(Availability.text(t.availableReason))]
                if let j = t.year { e["year"] = .whole(j) }
                return .object(e)
            }),
        ]
        if visible.count < items.count { o["hidden"] = .whole(items.count - visible.count) }
        if let m = message { o["message"] = .text(m) }
        return .object(o)
    }
}

/// Settings > Not playable. Identifiers: not_playable (heading), not_playable:<title>,
/// not_playable_more (next page), not_playable_empty.
struct UnplayableView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @FocusState private var focus: String?

    var body: some View {
        let l = ui.unplayable
        List {
            if let m = l.message { Text(m).foregroundStyle(Color.warningText) }
            if l.snapshot == .unknown { ProgressView() }
            if l.snapshot == .present, l.items.isEmpty {
                Text("All titles are playable.").foregroundStyle(.secondaryText).identifier("not_playable_empty")
            }
            if !l.items.isEmpty {
                Section {
                    ForEach(l.items.filter { ui.approval.visible($0.id) }, id: \.id) { t in
                        Button { openItem(t.id) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: Availability.symbol(t.availableReason)).foregroundStyle(Color.warningText)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(TasksView.name(t))
                                    Text([t.year.map(String.init), Availability.text(t.availableReason)].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondaryText)
                                }
                            }
                        }
                        .controllable("not_playable:\(t.id)", focus: $focus)
                    }
                    if l.next != nil {
                        Button("Load more") { Task { await l.load(server, new: false) } }
                            .controllable("not_playable_more", focus: $focus)
                    }
                } header: {
                    Text(l.count.map { String(localized: "Not playable (\($0))") } ?? String(localized: "Not playable"))
                        .font(.headline).foregroundStyle(.secondaryText)
                        .accessibilityAddTraits(.isHeader)
                        .identifier("not_playable")
                } footer: {
                    Text("Progress and watchlist are kept. When the file returns, the title is playable again.")
                        .font(.caption).foregroundStyle(.secondaryText)
                }
            }
        }
        .navigationTitle("Not playable")
        .task { await l.load(server) }
        .onDisappear { ui.unplayable.open = false }
        .focusSync($focus)
    }

    private func openItem(_ id: String) {
        ui.unplayable.open = false
        ui.settings = false
        ui.showTitle(id)
    }
}
