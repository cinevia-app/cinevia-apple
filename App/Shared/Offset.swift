import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation

/// Audio and subtitle offset per version, stored locally in UserDefaults (`app.offset`). Key: `file:<file_id>` for
/// versions from the server, `url:<address>` for files and addresses. Later on the server (request to the server
/// session, docs/offen.md); until then it only applies on this device.
@MainActor
final class OffsetStore {
    struct Value: Codable, Equatable, Sendable {
        /// Milliseconds, positive = later, 10 ms grid, ±5000
        var audioMs: Int = 0
        var subtitleMs: Int = 0
        var isZero: Bool { audioMs == 0 && subtitleMs == 0 }
    }

    static let key = "app.offset"
    /// At most this many versions; the most recently changed ones stay
    static let limit = 500
    private let defaults: UserDefaults
    private var values: [String: Value] = [:]
    private var order: [String] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let d = defaults.data(forKey: Self.key), let l = try? JSONDecoder().decode([Entry].self, from: d) {
            for e in l { values[e.variant] = e.value; order.append(e.variant) }
        }
        Self.shared = self
    }

    private struct Entry: Codable { var variant: String; var value: Value }

    /// Key of a version: from the server `file:<server_id>/<file_id>` (file IDs collide between servers), otherwise
    /// `url:<address>`; without a known server (test mode without an ID) `file:<file_id>` as before server choice
    static func variant(file: String?, url: URL?, server: String? = ServerKey.active) -> String? {
        if let file, !file.isEmpty { return server.map { "file:\($0)/\(file)" } ?? "file:\(file)" }
        return url.map { "url:\($0.absoluteString)" }
    }

    /// Assign legacy data (before server choice, `file:<id>` without server) to the server that was registered back then
    static func legacyData(server: String, defaults: UserDefaults = .standard) {
        rewrite(defaults) { f in f.hasPrefix("file:") && !f.dropFirst(5).contains("/") ? "file:\(server)/" + f.dropFirst(5) : f }
    }

    /// Server removed: drop its values
    static func forget(server: String, defaults: UserDefaults = .standard) {
        rewrite(defaults) { f in f.hasPrefix("file:\(server)/") ? nil : f }
    }

    private static func rewrite(_ defaults: UserDefaults, _ new: (String) -> String?) {
        guard let d = defaults.data(forKey: key), let l = try? JSONDecoder().decode([Entry].self, from: d) else { return }
        let n = l.compactMap { e in new(e.variant).map { Entry(variant: $0, value: e.value) } }
        guard n.map(\.variant) != l.map(\.variant) else { return }
        defaults.set(try? JSONEncoder().encode(n), forKey: key)
        shared?.reload()
    }

    /// The session's store (reloads after a rewrite)
    static weak var shared: OffsetStore?

    private func reload() {
        values = [:]
        order = []
        if let d = defaults.data(forKey: Self.key), let l = try? JSONDecoder().decode([Entry].self, from: d) {
            for e in l { values[e.variant] = e.value; order.append(e.variant) }
        }
    }

    func value(_ variant: String?) -> Value { variant.flatMap { values[$0] } ?? Value() }
    func saved(_ variant: String?) -> Bool { variant.map { values[$0] != nil } ?? false }

    func set(_ w: Value, forValue variant: String) {
        order.removeAll { $0 == variant }
        if w.isZero {
            values[variant] = nil
        } else {
            values[variant] = w
            order.append(variant)
            while order.count > Self.limit { values[order.removeFirst()] = nil }
        }
        let l = order.compactMap { f in values[f].map { Entry(variant: f, value: $0) } }
        defaults.set(try? JSONEncoder().encode(l), forKey: Self.key)
    }

    /// Milliseconds from engine seconds and back (10 ms grid)
    static func ms(_ s: Double) -> Int { Int((PlaybackEngine.normalizedOffset(s) * 1000).rounded()) }
    static func seconds(_ ms: Int) -> Double { PlaybackEngine.normalizedOffset(Double(ms) / 1000) }
}

extension AppSession {
    /// Set the offset of the current version: engine immediately (audio restarts at the position), remembered per
    /// version, for versions from the server also there (half a second after the last change so sliders do not flood).
    func setOffset(audioMs: Int? = nil, subtitleMs: Int? = nil, engine: PlaybackEngine) {
        if let t = audioMs { engine.setAudioOffset(OffsetStore.seconds(t)) }
        if let u = subtitleMs { engine.setSubtitleOffset(OffsetStore.seconds(u)) }
        guard let f = variant else { return }
        let w = OffsetStore.Value(audioMs: OffsetStore.ms(engine.audioOffset), subtitleMs: OffsetStore.ms(engine.subtitleOffset))
        offset.set(w, forValue: f)
        if let d = offsetFile, let s = offsetServer {
            offsetSendTask?.cancel()
            offsetSendTask = Task {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                isOffsetOnServer = await s.writeOffset(file: d, w) ? true : (s.isOffsetOnServer == false ? false : isOffsetOnServer)
            }
        }
    }

    /// When a version from the server starts: the server's value before the local one. If the server has none but
    /// the local store has one, the local one is uploaded (it comes from this device before server support).
    /// `upfront`: the same request, already started on opening (runs in parallel to the engine's prebuffer)
    func syncOffset(file: String, engine: PlaybackEngine, upfront: Task<OffsetStore.Value??, Never>? = nil) async {
        guard let s = offsetServer, let f = variant else { return }
        // nil: old server (then false: local only) or error (unknown)
        let read = if let upfront { await upfront.value } else { await s.getOffset(file: file) }
        guard let response = read else { isOffsetOnServer = s.isOffsetOnServer == false ? false : nil; return }
        if let w = response {
            isOffsetOnServer = true
            let local = offset.value(f)
            if w != local { offset.set(w, forValue: f) }
            engine.setAudioOffset(OffsetStore.seconds(w.audioMs))
            engine.setSubtitleOffset(OffsetStore.seconds(w.subtitleMs))
            LaunchArguments.log("OFFSET \(file) from server audio \(w.audioMs) subtitles \(w.subtitleMs)")
        } else {
            let local = offset.value(f)
            isOffsetOnServer = local.isZero ? true : await s.writeOffset(file: file, local)
        }
    }
}

extension OffsetState {
    /// "+120 ms", "-1,25 s" … for control texts (like the button texts in get_view)
    static func ms(_ v: Int) -> String { v == 0 ? "0 ms" : "\(v > 0 ? "+" : "")\(v) ms" }
    static func display(audio: Int, subtitles: Int) -> String {
        [audio != 0 ? "Audio \(ms(audio))" : nil, subtitles != 0 ? "Subtitles \(ms(subtitles))" : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Offset per version on the server (`GET`/`PUT /files/{file_id}/offset`, applies to all devices like progress).
@MainActor
protocol ServerOffsetStore: AnyObject {
    /// Stored value; `.some(nil)`: server knows the offset, never set; nil: no server, old server (404) or error
    func getOffset(file: String) async -> OffsetStore.Value??
    func writeOffset(file: String, _ w: OffsetStore.Value) async -> Bool
    /// nil: not asked yet; false: the server does not know the route
    var isOffsetOnServer: Bool? { get }
}

extension ServerConnection: ServerOffsetStore {
    func getOffset(file: String) async -> OffsetStore.Value?? {
        guard paired, let c = client, let a = entered?.address else { return nil }
        if offsetChecked != a { offsetChecked = a; isOffsetOnServer = nil }
        guard isOffsetOnServer != false else { return nil }
        do {
            let v = try await c.json(Offset.self, "GET", "/files/\(file)/offset")
            isOffsetOnServer = true
            return .some(v.changedAt == nil ? nil : OffsetStore.Value(audioMs: v.audioMs, subtitleMs: v.subtitleMs))
        } catch let f as ControlError where f.status == 404 {
            // Route unknown (server before 968fa43): continue locally, stop asking. File unknown: only this one
            if f.serverMessage?.code == "path_unknown" || f.serverMessage == nil && f.message.contains("Pfad") { isOffsetOnServer = false }
            LaunchArguments.log("OFFSET \(file) Server 404 (\(f.serverMessage?.code ?? f.message))")
            return nil
        } catch {
            LaunchArguments.log("OFFSET \(file) server error \(error)")
            return nil
        }
    }

    func writeOffset(file: String, _ w: OffsetStore.Value) async -> Bool {
        guard paired, let c = client, isOffsetOnServer != false else { return false }
        do {
            let v = try await c.json(Offset.self, "PUT", "/files/\(file)/offset",
                                     body: OffsetMessage(audioMs: w.audioMs, subtitleMs: w.subtitleMs))
            isOffsetOnServer = true
            LaunchArguments.log("OFFSET \(file) on server audio \(v.audioMs) subtitles \(v.subtitleMs)")
            return true
        } catch let f as ControlError where f.status == 404 {
            if f.serverMessage?.code == "path_unknown" || f.serverMessage == nil && f.message.contains("Pfad") { isOffsetOnServer = false }
            return false
        } catch {
            LaunchArguments.log("OFFSET \(file) write error \(error)")
            return false
        }
    }
}
