import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation

/// Server load during playback from the server (`GET /server` `last`, server session 17). If it is under load
/// (finding 09.11.2026: load 15, iowait up to 95 %, backup on the same RAID), the engine reads further ahead and
/// buffers more (`PlaybackEngine.serverLast`, buffering under network load). HUD and `diagnose` show the values.
///
/// Queried every 30 s while something from the server is playing; `/server` counts toward the rate limit, 2 per minute
/// are nothing.
@MainActor @Observable
final class ServerLoadWatchdog {
    static let shared = ServerLoadWatchdog()

    private(set) var last: Last?
    private(set) var queried: Date?
    /// Under load (per `assess`); only drops back after two calm queries so that it does not flap
    private(set) var high = false
    private(set) var reason: String?
    private(set) var queries = 0
    private(set) var failure: String?
    @ObservationIgnored private var calmInARow = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    nonisolated static let distance: Duration = .seconds(30)

    /// Thresholds: iowait from 40 %, load per core from 2, catalog query from 3 s. Unknown fields do not count.
    nonisolated static func assess(_ l: Last) -> String? {
        if let io = l.iowaitPercent, io >= 40 { return String(format: "iowait %.0f %%", io) }
        if let la = l.loadavg?.first, let k = l.cores, k > 0, la / Double(k) >= 2 {
            return String(format: "Load %.1f on %d cores", la, k)
        }
        if let ms = l.catalogMs, ms >= 3000 { return "Catalog \(ms) ms" }
        return nil
    }

    func observe(server: ServerConnection?, engine: PlaybackEngine) {
        task?.cancel()
        guard let server, !StutterLog.off("server_load") else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.queries(server, engine)
                try? await Task.sleep(for: Self.distance)
            }
        }
    }

    func stop(engine: PlaybackEngine) {
        task?.cancel()
        task = nil
        high = false
        reason = nil
        calmInARow = 0
        engine.serverUnderLoad = false
    }

    private func queries(_ server: ServerConnection, _ engine: PlaybackEngine) async {
        guard let client = server.client else { return }
        StutterLog.shared.work("server_last")
        do {
            let a = try await client.json(ServerDetails.self, "GET", "/server")
            queries += 1
            queried = Date()
            failure = nil
            last = a.last
            guard let l = a.last else { return } // older server without `last`
            if let g = Self.assess(l) {
                high = true
                reason = g
                calmInARow = 0
            } else if high {
                calmInARow += 1
                if calmInARow >= 2 { high = false; reason = nil; calmInARow = 0 }
            }
            engine.serverUnderLoad = high
        } catch {
            failure = (error as? ControlError)?.code ?? "\(error)"
        }
    }

    /// For HUD and `diagnose`
    func json() -> JSONValue {
        var o: [String: JSONValue] = ["queries": .whole(queries), "high": .bool(high)]
        if let l = last {
            if let la = l.loadavg { o["loadavg"] = .list(la.map { .number($0) }) }
            if let k = l.cores { o["cores"] = .whole(k) }
            if let io = l.iowaitPercent { o["iowait_percent"] = .number(io) }
            if let ms = l.catalogMs { o["catalog_ms"] = .whole(ms) }
            if let s = l.streamRunning { o["stream_running"] = .bool(s) }
        }
        if let reason { o["reason"] = .text(reason) }
        if let failure { o["error"] = .text(failure) }
        if let queried { o["forward_s"] = .whole(Int(Date().timeIntervalSince(queried))) }
        return .object(o)
    }

    /// "Load 1,2/4 · iowait 3 % · Catalog 40 ms" or nil without values
    var hudLine: String? {
        guard let l = last else { return failure.map { "Server: \($0)" } }
        var t: [String] = []
        if let la = l.loadavg?.first { t.append("Load " + String(format: "%.1f", la).replacingOccurrences(of: ".", with: ",") + (l.cores.map { "/\($0)" } ?? "")) }
        if let io = l.iowaitPercent { t.append(String(format: "iowait %.0f %%", io)) }
        if let ms = l.catalogMs { t.append("Catalog \(ms) ms") }
        if high { t.append("UNDER LOAD") }
        return t.isEmpty ? nil : t.joined(separator: " · ")
    }
}
