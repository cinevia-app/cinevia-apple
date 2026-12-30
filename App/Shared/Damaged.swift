import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// Damaged files (server: `File.integrity`, `TitleSummary.damaged`): the disc could not be read completely, parts of the
// movie are missing. The server finds them on its own (docs/server.md, "Damaged files"); the app says so on the detail
// page with the position, in tiles and episodes in short, and lists all of them under Settings > Read again
// (`GET /titles?damaged=true`). When the file is replaced, the notice disappears by itself.

enum Damaged {
    static let symbol = "exclamationmark.triangle"

    /// Short form for tiles and episodes
    static var short: String { String(localized: "Damaged", comment: "A movie file with missing parts, short form in a tile") }

    static func damage(_ f: File?) -> [FileIntegrity.Damage] { f?.integrity?.state == .damaged ? f?.integrity?.damage ?? [] : [] }

    /// "45:41–55:18, 1:02:10": the first three places; short ones only with their start
    static func places(_ d: [FileIntegrity.Damage]) -> String {
        var parts = d.prefix(3).map { p in
            p.to - p.from < 2 ? TimeFormat.text(p.from) : TimeFormat.text(p.from) + "–" + TimeFormat.text(p.to)
        }
        if d.count > 3 { parts.append(String(localized: "\(d.count - 3) more places", comment: "End of a list of positions in a movie")) }
        return parts.joined(separator: ", ")
    }

    /// Sentence for the detail page; nil for an intact or unchecked version
    static func text(_ f: File?) -> String? {
        guard f?.integrity?.state == .damaged else { return nil }
        let d = damage(f)
        guard !d.isEmpty else { return String(localized: "This disc could not be read completely. Please read it again.") }
        return String(localized: "This disc could not be read completely: picture or sound is missing at \(places(d)). Please read it again.")
    }
}

/// Settings > Read again: titles with a damaged file, with count and how far the server's check is
@Observable @MainActor
final class DamagedStore {
    enum Status: String { case unknown, present, failure }
    private(set) var snapshot = Status.unknown
    private(set) var items: [TitleSummary] = []
    /// According to the server; nil when it does not know `?damaged=`
    private(set) var count: Int?
    private(set) var next: Cursor?
    private(set) var message: String?
    private(set) var isSupported = true
    var open = false

    func load(_ server: ServerConnection, new: Bool = true) async {
        guard server.paired, let c = server.client else { empty(); return }
        if !new, next == nil { return }
        do {
            var query = [URLQueryItem(name: "damaged", value: "true"), URLQueryItem(name: "limit", value: "100"), ServerConnection.languageParameter]
            if !new, let next { query.append(URLQueryItem(name: "after", value: next)) }
            let e = try await c.json(SearchResult.self, "GET", "/titles", query: query)
            // An older server ignores the filter and returns everything
            let matching = e.items.filter { $0.damaged == true }
            isSupported = matching.count == e.items.count
            items = new ? matching : items + matching.filter { p in !items.contains { $0.id == p.id } }
            next = isSupported ? e.next : nil
            count = isSupported ? e.total ?? items.count : nil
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
        isSupported = true
    }

    /// "812 of 1,540 files checked"
    static func progress(_ s: JobOverview.IntegrityStatus?) -> String? {
        guard let s, s.total > 0 else { return nil }
        if s.paused == "off" { return String(localized: "The check for damaged files is switched off on the server.") }
        if s.checked >= s.total { return String(localized: "All \(s.total) files checked") }
        return String(localized: "\(s.checked) of \(s.total) files checked")
    }
}

/// Identifiers: damaged (heading), damaged:<title>, damaged_more (next page), damaged_empty, damaged_progress
struct DamagedView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @FocusState private var focus: String?

    var body: some View {
        let l = ui.damaged
        let s = ui.converter.overview?.integrity
        List {
            if let m = l.message { Text(m).foregroundStyle(Color.warningText) }
            if l.snapshot == .unknown { ProgressView() }
            if l.snapshot == .present, l.items.isEmpty {
                Text(l.isSupported ? "No damaged files found." : "This server does not check files for damage yet. Please update it.")
                    .foregroundStyle(.secondaryText).identifier("damaged_empty")
            }
            if !l.items.isEmpty {
                Section {
                    ForEach(l.items.filter { ui.approval.visible($0.id) }, id: \.id) { t in
                        Button {
                            l.open = false
                            ui.settings = false
                            ui.showTitle(t.id)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: Damaged.symbol).foregroundStyle(Color.warningText).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(TasksView.name(t))
                                    if let y = t.year { Text(verbatim: String(y)).font(.caption).foregroundStyle(.secondaryText) }
                                }
                            }
                        }
                        .controllable("damaged:\(t.id)", focus: $focus)
                    }
                    if l.next != nil {
                        Button("Load more") { Task { await l.load(server, new: false) } }
                            .controllable("damaged_more", focus: $focus)
                    }
                } header: {
                    Text("Read again (\(l.count ?? l.items.count))")
                        .font(.headline).foregroundStyle(.secondaryText)
                        .accessibilityAddTraits(.isHeader)
                        .identifier("damaged")
                } footer: {
                    Text("Parts of these discs could not be read. Clean the disc and read it again; the entry disappears once the new file has replaced the old one.")
                        .font(.caption).foregroundStyle(.secondaryText)
                }
            }
            if let p = DamagedStore.progress(s) {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(p)
                        if let s, s.checked < s.total, s.paused != "off" { ProgressView(value: Double(s.checked), total: Double(s.total)) }
                        if s?.paused == "playback" { Text("Paused while someone is watching.").font(.caption).foregroundStyle(.secondaryText) }
                    }
                    .accessibilityElement(children: .combine)
                    .identifier("damaged_progress")
                    #if os(tvOS)
                    .focusable()
                    #endif
                }
            }
        }
        .navigationTitle("Read again")
        .task {
            await l.load(server)
            await ui.converter.loadOverviewIfStale(server)
        }
        .onDisappear { ui.damaged.open = false }
        .focusSync($focus)
    }
}
