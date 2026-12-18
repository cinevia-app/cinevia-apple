import AVFoundation
import Foundation

/// Count interventions in the audio during playback (spike AC-3, clicks on the Apple TV): every change of the
/// synchronizer's rate (start, pause, buffering, playback rate), every setting of the clock (seeking, restarting), every
/// change of the renderer's volume (sleep timer fades out) and of the audio offset. Each one is a possible click; in a
/// calm run none should occur. `ENGINE_AUDIO_LOG=1` prints every change.
public struct AudioRegulation: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case rate, tick, volume, offset
    }

    /// Since the engine was opened, per kind
    public var total: [String: Int] = [:]
    /// In the last 60 s, per kind
    public var minute: [String: Int] = [:]
    /// Of these during playback: rate to 0 and back because the lead was missing (buffering), in the last 60 s
    public var bufferingPerMinute = 0
    /// Time-pitch algorithm of the audio renderer (`spectral` is bit-exact at rate 1.0, spike AC-3)
    public var algorithm = ""
    /// The latest interventions ("12.3 s rate 1→0 puffern")
    public var last: [String] = []

    /// Short form for HUD and log: "Rate 2 · Clock 1 · Vol. 0 · Offset 0 per min (Buffering 0) · spectral"
    public var line: String {
        let m = { (a: Kind) in self.minute[a.rawValue] ?? 0 }
        return "Rate \(m(.rate)) · Clock \(m(.tick)) · Vol. \(m(.volume)) · Offset \(m(.offset)) per min"
            + " (Buffering \(bufferingPerMinute)) · \(algorithm)"
    }
}

/// Engine counter (MainActor) for `AudioRegulation`
struct AudioRegulationCounter {
    private var events: [(time: Date, kind: AudioRegulation.Kind, forBuffering: Bool)] = []
    private var total: [AudioRegulation.Kind: Int] = [:]
    private var last: [String] = []
    var algorithm = ""
    let proto = ProcessInfo.processInfo.environment["ENGINE_AUDIO_LOG"] == "1"

    mutating func count(_ kind: AudioRegulation.Kind, near spot: Double, _ text: String, forBuffering: Bool = false) {
        let now = Date()
        events.append((now, kind, forBuffering))
        events.removeAll { now.timeIntervalSince($0.time) > 60 }
        total[kind, default: 0] += 1
        let line = String(format: "%.1f s ", spot.isFinite ? spot : 0) + "\(kind.rawValue) \(text)"
        last.append(line)
        if last.count > 8 { last.removeFirst(last.count - 8) }
        if proto { print("[Audio] \(line)") }
    }

    var snapshot: AudioRegulation {
        let now = Date()
        let fresh = events.filter { now.timeIntervalSince($0.time) <= 60 }
        var r = AudioRegulation()
        for a in AudioRegulation.Kind.allCases {
            r.total[a.rawValue] = total[a] ?? 0
            r.minute[a.rawValue] = fresh.filter { $0.kind == a }.count
        }
        r.bufferingPerMinute = fresh.filter(\.forBuffering).count
        r.algorithm = algorithm
        r.last = last
        return r
    }

    /// `ENGINE_AUDIO_ALGORITHM=spectral|timeDomain|varispeed` (measurement); default `spectral`
    static func algorithmFromEnvironment() -> AVAudioTimePitchAlgorithm {
        switch ProcessInfo.processInfo.environment["ENGINE_AUDIO_ALGORITHM"] {
        case "timeDomain": .timeDomain
        case "varispeed": .varispeed
        default: .spectral
        }
    }
}
