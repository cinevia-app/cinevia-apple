import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// Stage A of server choice (task Engine 13, docs/spike-12-multiple-servers.md): several paired servers, the library
// shows one. Caches and settings are stored per server under its `server_id` (key); switching happens on the "Server"
// screen (tvOS at the top of the library, iOS and macOS in the settings), removing only after confirmation on the
// screen.

/// What is stored per server on the device, and the move from the address to the `server_id`
@MainActor
enum ServerKey {
    /// Key of the registered server (set by `ServerConnection`); offset and own jobs read it
    static var active: String?

    /// File name as in the catalog, response and poster disk caches
    nonisolated static func sanitized(_ s: String) -> String { String(s.map { $0.isLetter || $0.isNumber ? $0 : "_" }) }

    nonisolated private static var caches: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0] }

    /// Folders and files of a server in the caches: Catalog/<s>[_<profil>].json, Catalog/responses/<s>[_<profil>],
    /// Poster/<s>, Backdrop/<s>
    nonisolated static func items(_ key: String) -> [URL] {
        let s = sanitized(key)
        var l: [URL] = []
        let fm = FileManager.default
        for folder in [caches.appending(path: "Catalog"), caches.appending(path: "Catalog").appending(path: "responses")] {
            for n in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
                let stem = n.hasSuffix(".json") ? String(n.dropLast(5)) : n
                if stem == s || stem.hasPrefix(s + "_") { l.append(folder.appending(path: n)) }
            }
        }
        for o in ["Poster", "Backdrop"] {
            let u = caches.appending(path: o).appending(path: s)
            if fm.fileExists(atPath: u.path) { l.append(u) }
        }
        return l
    }

    /// When the app learns the `server_id` of a server that was stored by address so far: caches, profile choice and
    /// pending progress move over. With `legacyData` (the server registered before server choice) also offset per
    /// version and own jobs that were stored without a server until then (once per device).
    static func migrate(from old: String, after new: String, legacyData: Bool = true, defaults: UserDefaults = .standard) {
        guard old != new else { return }
        let fm = FileManager.default
        let a = sanitized(old), n = sanitized(new)
        var number = 0
        for u in items(old) {
            let name = u.lastPathComponent
            let target = u.deletingLastPathComponent().appending(path: n + name.dropFirst(a.count))
            try? fm.removeItem(at: target)
            if (try? fm.moveItem(at: u, to: target)) != nil { number += 1 }
        }
        if let p = defaults.string(forKey: "app.profile." + old) {
            defaults.set(p, forKey: "app.profile." + new)
            defaults.removeObject(forKey: "app.profile." + old)
        }
        if defaults.bool(forKey: ProfilesModel.childKey(old)) {
            defaults.set(true, forKey: ProfilesModel.childKey(new))
            defaults.removeObject(forKey: ProfilesModel.childKey(old))
        }
        ProgressReporter.migrate(from: old, after: new, defaults: defaults)
        if legacyData, !defaults.bool(forKey: "server.legacy_matched") {
            defaults.set(true, forKey: "server.legacy_matched")
            OffsetStore.legacyData(server: new, defaults: defaults)
            if let e = defaults.stringArray(forKey: TaskStore.ownEntriesKey) {
                defaults.set(e, forKey: TaskStore.ownEntriesKey + "." + new)
                defaults.removeObject(forKey: TaskStore.ownEntriesKey)
            }
        }
        if active == old { active = new }
        Audit.app("Server key moved: \(old) -> \(new) (\(number) caches)")
    }

    /// Server removed: delete its caches and settings
    static func delete(_ key: String, address: String, defaults: UserDefaults = .standard) {
        for k in Set([key, address]) {
            for u in items(k) { try? FileManager.default.removeItem(at: u) }
            defaults.removeObject(forKey: "app.profile." + k)
            defaults.removeObject(forKey: ProfilesModel.childKey(k))
            defaults.removeObject(forKey: TaskStore.ownEntriesKey + "." + k)
            ProgressReporter.forget(k, defaults: defaults)
        }
        OffsetStore.forget(server: key, defaults: defaults)
    }

    /// Size of a server's caches in bytes (preview when removing)
    nonisolated static func size(_ key: String) -> Int {
        let fm = FileManager.default
        var sum = 0
        for u in items(key) {
            if let e = fm.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let d as URL in e { sum += (try? d.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
            }
            sum += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return sum
    }
}

/// Reachability of the paired servers for the traffic light of the server choice. The registered one follows the
/// ConnectionWatchdog, the parked ones are probed once when the page opens (`GET /health`, otherwise
/// `GET /server`, without token, timeout 5 s).
@Observable @MainActor
final class ServerPickerStore {
    enum TrafficLight: String, Sendable {
        /// reachable
        case green
        /// a probe is running or the watchdog is probing right now
        case yellow
        /// not reachable
        case red
        /// not probed yet
        case gray
    }

    /// Traffic light per parked server (key)
    private(set) var trafficLight: [String: TrafficLight] = [:]
    /// Error text of the last probe per server
    private(set) var failure: [String: String] = [:]
    /// Message after switching or removing (page and `get_view`)
    var message: String?
    /// Server whose removal is to be confirmed right now (dialog on the screen)
    var removalPrompt: String?
    var open = false

    /// Traffic light of a server: the registered one from the watchdog, the others from the last probe
    func trafficLight(_ e: ServerConnection.Registered, server: ServerConnection, watchdog: ConnectionWatchdog) -> TrafficLight {
        if e.key == server.key {
            switch watchdog.state {
            case .connected: return .green
            case .check: return .yellow
            case .separated: return .red
            }
        }
        return trafficLight[e.key] ?? .gray
    }

    static func text(_ a: TrafficLight) -> String {
        switch a {
        case .green: String(localized: "reachable")
        case .yellow: String(localized: "checking")
        case .red: String(localized: "unavailable")
        case .gray: String(localized: "unknown")
        }
    }

    /// Probe all parked servers once (in parallel)
    func check(_ server: ServerConnection) async {
        let list = server.further
        for w in list { trafficLight[w.key] = .yellow }
        // In parallel: one task per server (on the MainActor, the probes themselves wait on the network)
        let runs = list.map { w in (w.key, Task { await Self.probe(w) }) }
        for (k, t) in runs {
            let f = await t.value
            trafficLight[k] = f == nil ? .green : .red
            failure[k] = f
        }
    }

    /// A probe without token using the watchdog's path (/health, older servers /server): nil = reachable, otherwise the error
    static func probe(_ w: ServerConnection.Registered) async -> String? {
        do {
            guard let v = ConnectionWatchdog.shared else { return "no watchdog" }
            try await v.probe(w)
            return nil
        } catch {
            return (error as? ControlError)?.message ?? "\(error)"
        }
    }

    /// For `list_servers` and the screen
    func json(_ server: ServerConnection, watchdog: ConnectionWatchdog) -> [JSONValue] {
        server.pairedEntries.map { e in
            let a = trafficLight(e, server: server, watchdog: watchdog)
            var o: [String: JSONValue] = ["name": .text(e.name), "address": .text(e.address), "key": .text(e.key),
                                         "active": .bool(e.key == server.key), "traffic_light": .text(a.rawValue)]
            o["server_id"] = e.serverID.map(JSONValue.text) ?? .null
            if let f = failure[e.key], e.key != server.key { o["error"] = .text(f) }
            return .object(o)
        }
    }
}

/// "Server" screen (`server_choice`): all paired servers with name, address and traffic light, "Switch", "Remove …"
/// (with confirmation) and "Pair Another Server …". Identifiers: `server_choice:<key>`, `server_toggle:<key>`,
/// `server_remove:<key>`, `server_add`, `server_remove_confirm`.
struct ServerPickerView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @Environment(AppSession.self) private var session
    @Environment(PlaybackEngine.self) private var engine
    @FocusState private var focus: String?

    var body: some View {
        let cache = ui.serverPicker
        Form {
            Section {
                ForEach(server.pairedEntries, id: \.key) { e in
                    line(e, cache: cache)
                }
                if server.pairedEntries.isEmpty { Text("No server paired.").foregroundStyle(.secondaryText) }
            } header: {
                Text("Paired Servers")
            } footer: {
                Text("The library always shows one server. Progress, watchlist and cache are kept separately for each server.")
            }
            Section {
                Button("Pair Another Server …") {
                    ui.addServer(server)
                }
                .identifier("server_add")
            }
            if let m = cache.message {
                Section { Text(m).foregroundStyle(.secondaryText) }
                    .identifier("server_choice_message")
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Server")
        .task { await cache.check(server) }
        .confirmationDialog(Self.question(server, cache), isPresented: Binding(get: { cache.removalPrompt != nil },
                                                                          set: { if !$0 { cache.removalPrompt = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                guard let k = cache.removalPrompt else { return }
                cache.removalPrompt = nil
                Task { await ui.removeServer(k, server: server, session: session, engine: engine) }
            }
            .identifier("server_remove_confirm")
            Button("Cancel", role: .cancel) { cache.removalPrompt = nil }
                .identifier("server_remove_cancel")
        } message: {
            Text(Self.hint(server, cache, reporter: ui.progress))
        }
        .focusSync($focus)
    }

    @ViewBuilder
    private func line(_ e: ServerConnection.Registered, cache: ServerPickerStore) -> some View {
        let active = e.key == server.key
        let a = cache.trafficLight(e, server: server, watchdog: ui.connection)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: a == .green ? "circle.fill" : a == .red ? "exclamationmark.circle.fill" : "circle.dotted")
                    .foregroundStyle(a == .green ? Color.accent : a == .red ? Color.failure : Color.secondaryText)
                    .accessibilityHidden(true)
                Text(e.name).font(.headline)
                if active { Text("active").font(.caption).foregroundStyle(.secondaryText) }
            }
            Text(e.address).font(.caption).monospaced().foregroundStyle(.secondaryText)
            Text(ServerPickerStore.text(a)).font(.caption).foregroundStyle(a == .red ? Color.failure : Color.secondaryText)
        }
        .accessibilityElement(children: .combine)
        .identifier("server_choice:" + e.key)
        if !active {
            Button("Switch to \(e.name)") {
                Task { await ui.switchServer(e.key, server: server, session: session, engine: engine) }
            }
            .controllable("server_toggle:" + e.key, focus: $focus)
        }
        Button("Remove \(e.name) …", role: .destructive) { cache.removalPrompt = e.key }
            .controllable("server_remove:" + e.key, focus: $focus)
    }

    static func question(_ server: ServerConnection, _ cache: ServerPickerStore) -> String {
        let name = cache.removalPrompt.flatMap { server.pairedEntry($0)?.name } ?? ""
        return String(localized: "Remove \(name)?")
    }

    static func hint(_ server: ServerConnection, _ cache: ServerPickerStore, reporter: ProgressReporter?) -> String {
        guard let k = cache.removalPrompt, let v = try? server.removalPreview(k, pending: reporter?.pending(k) ?? 0) else { return "" }
        return text(v)
    }

    /// Sentence for the preview (dialog and control `preview_server_removal`)
    static func text(_ v: ServerConnection.RemovalPreview) -> String {
        var s = String(localized: "The pairing and everything cached from this server are deleted on this device. The device stays registered on the server.")
        if v.pending > 0 { s += " " + String(localized: "\(v.pending) progress updates not yet sent will be lost.") }
        if v.active {
            s += " " + (v.following.map { String(localized: "The library will then show \($0.name).") }
                        ?? String(localized: "No server will be set up afterwards."))
        }
        return s
    }
}

/// Output of the preview for control (`preview_server_removal`)
@MainActor
enum ServerFacadeText {
    static func preview(_ v: ServerConnection.RemovalPreview) -> JSONValue {
        var o: [String: JSONValue] = ["probe": true, "name": .text(v.server.name), "address": .text(v.server.address),
                                     "key": .text(v.server.key), "active": .bool(v.active), "pending": .whole(v.pending),
                                     "cache_bytes": .whole(ServerKey.size(v.server.key)),
                                     "text": .text(ServerPickerView.text(v))]
        o["server_id"] = v.server.serverID.map(JSONValue.text) ?? .null
        if let d = v.following { o["next"] = ["name": .text(d.name), "address": .text(d.address), "key": .text(d.key)] }
        return .object(o)
    }
}
