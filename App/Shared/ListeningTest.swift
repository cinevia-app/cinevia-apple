import CineviaEngine
import CineviaProtocol
import Foundation

/// Listening test (run AM of the device test): what a person hears at the TV is backed by the numbers under
/// `diagnose` → `listening_test`. Which audio path is running (DTS core in the app, Dolby by the system or self-decoded),
/// the counters since opening (underruns, late, flushed, discarded, discontinuities) and the interventions in the audio of the
/// last 60 s (HUD line "Interventions per min"). `check` says per item whether the numbers are right; whether it crackles,
/// only the ear can tell (`ohr` stays open and is in the owner's report).
enum ListeningTest {
    /// Audio path from the engine's format ("DTS core (software) 48000 Hz 6 ch", "AC-3 (self-decoded) …", "AC-3 …")
    static func audioPath(_ format: String?) -> String {
        guard let f = format else { return "no_audio" }
        if f.hasPrefix("DTS core") { return "dts_core" }
        if f.contains("(self-decoded)") { return "dolby_self" }
        if f.hasPrefix("AC-3") || f.hasPrefix("E-AC-3") { return "dolby_system" }
        return "system"
    }

    /// Block for `diagnose`. `audioPCM`: setting "Decode Dolby Digital in the app" (applies from the next open).
    static func snapshot(_ d: PlaybackDiagnostics, titleID: String?, fileID: String?, audioPCM: Bool) -> JSONValue {
        let method = audioPath(d.audioFormat)
        var o: [String: JSONValue] = [
            "audio_path": .text(method), "state": .text(d.state), "position_s": .number((d.time * 10).rounded() / 10),
            "dolby_self_setting": .bool(audioPCM),
            "hint": .text("Numbers since opening; interventions over the last 60 s (meaningful only after a minute of calm playback). Whether it crackles, only a person can hear."),
        ]
        if let t = titleID { o["title_id"] = .text(t) }
        if let t = fileID { o["file_id"] = .text(t) }
        if let f = d.audioFormat { o["audio_format"] = .text(f) }
        if let dec = d.audioDecoder { o["audio_decoder"] = .text(dec) }
        // Ran calmly since the last start or seek (first audio packet after it)
        let quiet = d.audioStart.map { max(0, d.time - $0) }
        if let r = quiet { o["calm_s"] = .number((r * 10).rounded() / 10) }
        // Setting and running path do not match: the movie was opened before switching
        let dolby = method == "dolby_system" || method == "dolby_self"
        if dolby, audioPCM != (method == "dolby_self") {
            o["new_open"] = .text("Setting \(audioPCM ? "on" : "off"), still running \(method): restart playback")
        }
        let discarded = d.audioBroken + d.audioDuplicate
        o["discarded"] = .whole(discarded)
        var p: [String: JSONValue] = [:]
        if let fromPoint = d.audioBuffer {
            o["underruns"] = .whole(fromPoint.underruns)
            o["late"] = .whole(fromPoint.late)
            o["purged"] = .whole(fromPoint.autoFlushes)
            o["buffer"] = .whole(fromPoint.bufferingStops)
            o["jumps"] = .whole(fromPoint.discontinuities)
            o["matched"] = .whole(fromPoint.retimed)
            if let s = fromPoint.seconds { o["audio_buffer_s"] = .number((s * 10).rounded() / 10) }
            p["underruns_0"] = .bool(fromPoint.underruns == 0 && fromPoint.late == 0)
            p["never_purged"] = .bool(fromPoint.autoFlushes == 0)
            // A real discontinuity every few minutes occurs in the stream (Blade Runner: one in 10 min, run AG)
            p["jumps_at_most_2"] = .bool(fromPoint.discontinuities <= 2)
        }
        p["nothing_discarded"] = .bool(discarded == 0)
        if let r = d.audioRegulation {
            var m: [String: JSONValue] = [:]
            for a in AudioRegulation.Kind.allCases { m[a.rawValue] = .whole(r.minute[a.rawValue] ?? 0) }
            m["buffer"] = .whole(r.bufferingPerMinute)
            o["interventions_min"] = .object(m)
            o["interventions_total"] = .object(r.total.mapValues { .whole($0) })
            o["algorithm"] = .text(r.algorithm)
            if !r.last.isEmpty { o["interventions_last"] = .list(r.last.suffix(5).map { .text($0) }) }
            // Start and seek count as an intervention themselves: check only after a good minute of calm playback
            p["interventions_last_minute_0"] = (quiet ?? 0) < 65 ? .null
                : .bool(r.minute.values.allSatisfy { $0 == 0 } && r.bufferingPerMinute == 0)
        }
        o["check"] = .object(p)
        // null (not yet checkable) does not count against it
        o["numbers_good"] = .bool(d.audioBuffer != nil && p.values.allSatisfy { $0.bool != false })
        return .object(o)
    }
}
