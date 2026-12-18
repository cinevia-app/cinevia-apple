import CineviaControl
import CineviaEngine
import CineviaProtocol
import Foundation
import SwiftUI

// Diagnostics attachment for Feedback & Support (optional feedback package, switch JKS_FEEDBACK): the last minute of playback (60 DIAGNOSE lines, one per
// second), display mode, server version and state, device model, app version. Without credentials, without names of
// device, server or user, paths only with the last component.
//
// The kit (0.31.0) has no attachments: the text goes to the same ticket as a second message after sending
// (`FeedbackStore.reply`), visible in the form's history. Checkbox "Attach diagnostics" (on by default,
// setting app.feedback_diagnose) and preview are below the form.

/// Ring buffer of the last DIAGNOSE lines (during playback one per second, even without -diagnose). Short form
/// (time, state, rate, lead, video/audio sent and discarded, queues, buffering, dropouts, errors), so that
/// 60 lines fit into one message (10,000 characters); the last full state (JSON like -diagnose) is added once.
@MainActor
final class DiagnosticsLog {
    static let shared = DiagnosticsLog()
    static let count = 60

    private(set) var lines: [String] = []
    /// Last full state, sanitized only when read (previously every second on the main thread, run AL)
    var lastFull: String? { lastFullRaw.map { Privacy.sanitize(String(decoding: $0, as: UTF8.self)) } }
    private var lastFullRaw: Data?

    func record(_ line: String) {
        lines.append(Privacy.sanitize(line))
        if lines.count > Self.count { lines.removeFirst(lines.count - Self.count) }
    }

    func record(_ d: PlaybackDiagnostics) {
        StutterLog.shared.work("diagnose_log") {
            record(Self.short(d))
            lastFullRaw = try? JSONEncoder().encode(d)
        }
    }

    /// "DIAGNOSE 12.3 playing r1 ahead 4.0 video 53/0 audio 140/0 queued 3/5 dropouts 1 feeder: …"
    nonisolated static func short(_ d: PlaybackDiagnostics) -> String {
        var t = "DIAGNOSE \(String(format: "%.1f", d.time)) \(d.state) r\(String(format: "%g", d.rate))"
        if let a = d.ahead { t += " ahead \(String(format: "%.1f", a))" }
        t += " video \(d.videoEnqueued)/\(d.videoHidden) audio \(d.audioEnqueued)/\(d.audioDropped) queued \(d.videoQueued)/\(d.audioQueued)"
        if d.buffering { t += " buffering" }
        if d.stalls > 0 { t += " dropouts \(d.stalls)" }
        if !d.readyForDisplay { t += " no_image" }
        if d.audioBroken + d.audioDuplicate > 0 { t += " ton_verworfen \(d.audioBroken)/\(d.audioDuplicate)" }
        if d.stallCount > 0 { t += " stalls \(d.stallCount)" }
        for (k, v) in [("video_errors", d.videoRendererError), ("audio_errors", d.audioRendererError), ("feeder", d.feederFailure),
                       ("problem", d.videoProblem)] {
            if let v, !v.isEmpty { t += " \(k): \(v.prefix(160))" }
        }
        return t
    }

    /// Record the engine's state every second during playback
    func startRecording(_ engine: PlaybackEngine) async {
        while !Task.isCancelled, engine.state == .playing || engine.isBuffering, !StutterLog.off("protocol") {
            record(await engine.diagnostics())
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

/// Removes what does not belong in a ticket: tokens, keys, user and device names in paths
enum Privacy {
    /// Values that must never appear in the text (tokens of the current session), set by the app at launch
    nonisolated(unsafe) static var secrets: [String] = []

    static func sanitize(_ s: String) -> String {
        var t = s
        for g in secrets where g.count >= 4 { t = t.replacingOccurrences(of: g, with: "…") }
        let rules: [(String, String)] = [
            // Authorization header and token in addresses
            (#"(?i)bearer\s+[^\s"',]+"#, "Bearer …"),
            (#"(?i)(token|access_token|key|key|passwort|password|pin)(["']?\s*[=:]\s*["']?)[^\s"'&,}]+"#, "$1$2…"),
            // Absolute paths (also with spaces, up to the end of the string): only the last component, user and
            // folder names stay out
            (#"file://[^"'\n]*/([^/"'\n]+)"#, "file://…/$1"),
            (#"(?<![A-Za-z0-9:/.])/(?:Users|home|private|var|Volumes|mnt|media|srv|data|tmp)/[^"'\n]*/([^/"'\n]+)"#, "…/$1"),
            // Long random sequences (tokens without a label)
            (#"\b[A-Za-z0-9_\-]{32,}\b"#, "…"),
        ]
        for (pattern, fallback) in rules {
            t = t.replacingOccurrences(of: pattern, with: fallback, options: .regularExpression)
        }
        return t
    }
}

/// Text of the attachment
@MainActor
enum DiagnosticsAttachment {
    /// Maximum length (the ticket takes 10,000 characters per message); too long: the oldest DIAGNOSE lines are dropped
    static let atMost = 9_800

    static func create(engine: PlaybackEngine, server: ServerConnection) async -> String {
        Privacy.secrets = [server.token, LaunchArguments.value("-server-token"), LaunchArguments.value("-control-token")].compactMap { $0 }
        var header: [String] = ["Diagnostics (attached automatically)", ""]
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        header.append("App: \(version) (\(build)), channel \(SharedComponents.channelName)")
        header.append("Device: \(DeviceModel.model), \(DeviceModel.system)")
        header.append("Server: \(await serverStatus(server))")
        // Deprecation header of the server (old names): should be 0, the app sends the new ones
        let stale = StaleCounter.shared.snapshot
        if !stale.isEmpty {
            header.append("Deprecation: " + stale.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.count)×" }.joined(separator: ", "))
        }
        if let a = try? JSONEncoder().encode(DisplayMode.shared.snapshot()) {
            header.append("Display mode: " + String(decoding: a, as: UTF8.self))
        }
        header.append("Playback: \(engine.state), \(Int(engine.currentTime)) of \(Int(engine.duration)) s")
        var lines = DiagnosticsLog.shared.lines
        if let v = DiagnosticsLog.shared.lastFull { header.append("Last full state: " + v) }
        header.append("")
        header.append(lines.isEmpty ? "No DIAGNOSE lines (no playback since launch)." : "Last \(lines.count) DIAGNOSE lines (one per second):")
        var text = (header + lines).joined(separator: "\n")
        while text.count > atMost, !lines.isEmpty {
            lines.removeFirst()
            text = (header + ["(truncated)"] + lines).joined(separator: "\n")
        }
        return Privacy.sanitize(String(text.prefix(atMost)))
    }

    /// "cinevia-server 0.9.1, protocol 1.0.0, extensions hls_remux, …; paired, rights read, play"
    static func serverStatus(_ server: ServerConnection) async -> String {
        guard let client = server.client else { return "none registered" }
        guard let response = try? await client.sendMessage("GET", "/server"),
              let a = try? JSONDecoder().decode(ServerDetails.self, from: response.data) else {
            return "unreachable" + (server.paired ? ", paired" : "")
        }
        var parts = ["\(a.software?.name ?? "Server") \(a.software?.version ?? "?")", "protocol \(a.protocolVersion)"]
        if !a.extensions.isEmpty { parts.append("extensions \(a.extensions.map(\.rawValue).joined(separator: ", "))") }
        parts.append(server.paired ? "paired" : "not paired")
        return parts.joined(separator: ", ")
    }
}

/// Model and system without the device's name ("Mac15,3, macOS 27.0")
enum DeviceModel {
    static var model: String {
        #if os(macOS)
        let key = "hw.model"
        #else
        let key = "hw.machine"
        #endif
        var size = 0
        sysctlbyname(key, nil, &size, nil, 0)
        guard size > 0 else { return "?" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname(key, &buffer, &size, nil, 0)
        let raw = String(cString: buffer)
        #if targetEnvironment(simulator)
        return "Simulator (\(ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? raw))"
        #else
        return raw
        #endif
    }

    static var system: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if os(macOS)
        let name = "macOS"
        #elseif os(tvOS)
        let name = "tvOS"
        #else
        let name = "iOS"
        #endif
        return "\(name) \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}

