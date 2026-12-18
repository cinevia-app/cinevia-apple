import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// Watchlist per device account on the server (server session 7, like progress): GET /lists/watchlist,
// PUT/DELETE /lists/watchlist/{title_id}. The app keeps the IDs (most recent first) and looks up names in the
// title list or via GET /titles/{id}. Server without the route (404 "unknown path"): no watchlist,
// heart and row stay hidden. The app does not evaluate the `list.changed` event; it reloads when the
// library appears (like Continue Watching) and after each of its own changes.

extension ServerConnection {
    struct WatchlistPage: Decodable {
        struct Entry: Decodable {
            var titleId: String
            /// Short form of the title (server c6e8e76); then the row needs no GET /titles per entry
            var title: TitleSummary?
            enum CodingKeys: String, CodingKey { case titleId = "title_id", title }
        }
        var items: [Entry]
        var next: Cursor?
    }

    /// All titles on the watchlist (ID and, if the server sends it along, short form), most recent first; nil: server
    /// without a watchlist
    func watchlist() async throws -> [(id: String, title: TitleSummary?)]? {
        guard paired, let c = client else { throw ControlError("no_server", "No paired server.") }
        do {
            var ids: [(id: String, title: TitleSummary?)] = []
            var after: Cursor?
            repeat {
                var query = [URLQueryItem(name: "limit", value: "500")]
                if let after { query.append(URLQueryItem(name: "after", value: after)) }
                let s = try await c.json(WatchlistPage.self, "GET", "/lists/watchlist", query: query)
                ids += s.items.map { ($0.titleId, $0.title) }
                // Never into a query loop: an empty page or the same cursor again ends paging
                after = s.items.isEmpty || s.next == after ? nil : s.next
            } while after != nil && ids.count < 5000
            return ids
        } catch let f as ControlError where f.status == 404 && Self.isUnknownPath(f) {
            return nil
        }
    }

    /// PUT or DELETE /lists/watchlist/{title_id}; false: server without a watchlist
    func remember(_ title: String, _ on: Bool) async throws -> Bool {
        guard paired, let c = client else { throw ControlError("no_server", "No paired server.") }
        do {
            _ = try await c.sendMessage(on ? "PUT" : "DELETE", "/lists/watchlist/\(Self.pathComponent(title))", body: on ? Data("{}".utf8) : nil)
            return true
        } catch let f as ControlError where f.status == 404 && Self.isUnknownPath(f) {
            return false
        } catch let f as ControlError where f.status == 404 && !on {
            return true // was not on the watchlist
        }
    }
}

/// Watchlist on disk (response disk cache)
struct WatchlistDisk: Codable {
    var ids: [String]
    var short: [String: TitleSummary]
}

@Observable @MainActor
final class WatchlistModel {
    enum Status: String { case unknown, present, absent = "not_present" }

    private(set) var snapshot: Status = .unknown
    /// Title IDs on the watchlist, most recent first
    private(set) var ids: [String] = []
    private(set) var message: String?
    /// Name, year, series per title on the watchlist (from the title list or looked up)
    private(set) var short: [String: TitleSummary] = [:]
    @ObservationIgnored var approval: AgeRating?
    @ObservationIgnored private var query = 0

    var available: Bool { snapshot == .present }
    func contains(_ id: String) -> Bool { ids.contains(id) }
    /// Without the titles hidden by the age rating
    var visible: [String] { approval.map { f in ids.filter { f.visible($0) } } ?? ids }

    func empty() {
        query += 1
        loadedWhen = nil
        snapshot = .unknown
        ids = []
        short = [:]
        message = nil
    }

    /// When last fully loaded, and the running query (`loadIfStale` shares it)
    @ObservationIgnored private var loadedWhen: Date?
    @ObservationIgnored private var running: Task<Void, Never>?

    /// Load if never loaded or loaded more than `alter` seconds ago; a running query is awaited instead of
    /// sending a second one (way back to the library, title page, control)
    func loadIfStale(_ server: ServerConnection, list: TitleList, alter: TimeInterval = 30) async {
        if let t = running { await t.value; return }
        if snapshot != .unknown, let g = loadedWhen, Date().timeIntervalSince(g) < alter { return }
        await load(server, list: list)
    }

    func load(_ server: ServerConnection, list: TitleList) async {
        let t = Task { @MainActor in await self.loadNow(server, list: list) }
        running = t
        await t.value
        if running == t { running = nil }
    }

    private func loadNow(_ server: ServerConnection, list: TitleList) async {
        query += 1
        let nr = query
        do {
            guard let new = try await server.watchlist() else {
                guard nr == query else { return }
                snapshot = .absent
                ids = []
                loadedWhen = Date()
                return
            }
            guard nr == query else { return }
            ids = new.map(\.id)
            for e in new { if let t = e.title { short[e.id] = t } }
            snapshot = .present
            message = nil
            loadedWhen = Date()
            await supplement(server, list: list)
            // For a launch without a server (Connection.swift)
            if let disk = ResponseDisk.forValue(server, profile: list.profile) {
                disk.writeFile(WatchlistDisk(ids: ids, short: short.filter { ids.contains($0.key) }), "watchlist")
            }
        } catch let f as ControlError where f.isConnectionError {
            guard nr == query else { return }
            // Server gone: the row stays; if empty (launch without a server), then from disk
            if snapshot == .unknown, let disk = ResponseDisk.forValue(server, profile: list.profile),
               let m = disk.readFile(WatchlistDisk.self, "watchlist") {
                ids = m.ids
                short = m.short
                snapshot = .present
            }
            message = snapshot == .unknown ? ErrorText.display(f) : nil
        } catch {
            guard nr == query else { return }
            message = ErrorText.display(error)
            StartupSequence.again("watchlist", after: error) { [weak self] in await self?.load(server, list: list) }
        }
    }

    /// Names for the row: from the title list, otherwise look up (at most 30, shared cache)
    private func supplement(_ server: ServerConnection, list: TitleList) async {
        for t in list.items where ids.contains(t.id) { short[t.id] = t }
        let missing = Array(ids.filter { short[$0] == nil }.prefix(30))
        for (id, k) in await list.lookUp(missing, server) { short[id] = k }
    }

    /// Add or remove; immediately in the UI, reverted on an error
    func set(_ id: String, _ on: Bool, server: ServerConnection, list: TitleList) async throws {
        guard snapshot != .absent else { throw ControlError("no_watchlist", "The server has no watchlist.", status: 409) }
        let before = ids
        if on { if !ids.contains(id) { ids.insert(id, at: 0) } } else { ids.removeAll { $0 == id } }
        do {
            guard try await server.remember(id, on) else {
                snapshot = .absent
                ids = []
                throw ControlError("no_watchlist", "The server has no watchlist.", status: 409)
            }
            snapshot = .present
            if on { await supplement(server, list: list) }
        } catch {
            ids = before
            message = ErrorText.display(error)
            throw error
        }
    }

    func name(_ id: String) -> String { short[id]?.title ?? id }
    func year(_ id: String) -> Int? { short[id]?.year }
    func series(_ id: String) -> String? { short[id]?.series.map(Series.key) }

    func json() -> JSONValue {
        ["available": .bool(available), "snapshot": .text(snapshot.rawValue),
         "items": .list(visible.map { id in
             var o: [String: JSONValue] = ["title_id": .text(id), "title": .text(name(id))]
             if let j = short[id]?.year { o["year"] = .whole(j) }
             return .object(o)
         }),
         "hidden": .whole(ids.count - visible.count),
         "message": message.map { .text($0) } ?? .null]
    }
}

/// Heart: add to or remove from the watchlist. Only if the server has a watchlist. Identifier `remember`.
struct WatchlistButton: View {
    @Environment(AppUI.self) private var ui
    @Environment(ServerConnection.self) private var server
    let titleID: String

    var body: some View {
        let m = ui.watchlist
        if m.available {
            let on = m.contains(titleID)
            Button {
                Task { try? await m.set(titleID, !on, server: server, list: ui.titleList) }
            } label: {
                Label(on ? String(localized: "On Watchlist") : String(localized: "Add to watchlist"), systemImage: on ? "heart.fill" : "heart")
            }
            .accessibilityLabel(on ? String(localized: "Remove from Watchlist") : String(localized: "Add to Watchlist"))
            .accessibilityValue(on ? String(localized: "on watchlist") : String(localized: "not on watchlist"))
            .identifier("remember")
        }
    }
}
