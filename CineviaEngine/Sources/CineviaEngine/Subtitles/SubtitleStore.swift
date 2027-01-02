import Foundation

/// A text subtitle with absolute time on the media's timeline.
public struct SubtitleCue: Sendable, Equatable {
    public var start: Nanoseconds
    public var end: Nanoseconds
    public var text: String
}

public enum SubtitleText {
    /// Codecs whose content is shown as text
    public static func isText(_ codecID: String) -> Bool { codecID == "S_TEXT/UTF8" }
    /// Bitmap subtitles that the engine decodes itself (PGS, VobSub)
    public static func isBitmap(_ codecID: String) -> Bool { codecID == "S_HDMV/PGS" || codecID == "S_VOBSUB" }

    /// Matroska S_TEXT/UTF8 (SRT): plain text, simple markup (<i>, <b>, <font …>) is removed.
    /// Without BlockDuration the subtitle lasts 5 s.
    public static func cue(from p: MediaPacket) -> SubtitleCue? {
        guard let raw = p.frames.first, let s = String(data: raw, encoding: .utf8) else { return nil }
        let text = clean(s)
        guard !text.isEmpty else { return nil }
        return SubtitleCue(start: p.timestamp, end: p.timestamp + (p.duration ?? 5_000_000_000), text: text)
    }

    static func clean(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "\r\n", with: "\n")
        out = out.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression) // ASS overrides in SRT
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Collects subtitles while reading. The feeder reads ~2 s ahead of the clock, so the cues are
/// ready in time. Text cues stay for the whole session (small; available immediately after rewinding),
/// PGS display sets only in a window around the read position (bitmaps are large).
public final class SubtitleStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cues: [UInt64: [SubtitleCue]] = [:]
    private var pgs: [UInt64: [PGSDisplaySet]] = [:]
    private var decoders: [UInt64: PGSDecoder] = [:]
    private var vobSub: [UInt64: VobSub.Setup] = [:]
    private var pgsErrors = 0
    private var pgsDecoded = 0

    /// PGS display sets lying more than this behind the newest one are discarded
    static let pgsWindow: Nanoseconds = 30_000_000_000

    public init() {}

    func add(_ p: MediaPacket, track: MediaTrack) {
        if SubtitleText.isText(track.codecID) {
            guard let cue = SubtitleText.cue(from: p) else { return }
            lock.withLock {
                var list = cues[track.number, default: []]
                if list.contains(where: { $0.start == cue.start && $0.text == cue.text }) { return }
                let i = list.firstIndex { $0.start > cue.start } ?? list.endIndex
                list.insert(cue, at: i)
                cues[track.number] = list
            }
        } else if SubtitleText.isBitmap(track.codecID) {
            lock.withLock {
                var sets: [PGSDisplaySet] = []
                if track.codecID == "S_VOBSUB" {
                    let setup = vobSub[track.number] ?? VobSub.setup(track.codecPrivate)
                    vobSub[track.number] = setup
                    for f in p.frames {
                        do { sets += try VobSub.decode(f, time: p.timestamp, setup: setup) } catch { pgsErrors += 1 }
                    }
                } else {
                    var dec = decoders[track.number, default: PGSDecoder()]
                    for f in p.frames {
                        do { sets += try dec.feed(f, time: p.timestamp) } catch { pgsErrors += 1 }
                    }
                    decoders[track.number] = dec
                }
                guard !sets.isEmpty else { return }
                pgsDecoded += sets.count
                var list = pgs[track.number, default: []]
                for s in sets where !list.contains(where: { $0.time == s.time }) {
                    let i = list.firstIndex { $0.time > s.time } ?? list.endIndex
                    list.insert(s, at: i)
                }
                if let newest = list.last?.time { list.removeAll { $0.time < newest - Self.pgsWindow } }
                pgs[track.number] = list
            }
        }
    }

    /// Reading goes on at another place. The PGS state (palettes, objects of the epoch) is no longer valid. The bitmaps held
    /// only stay if `time` lies in the stretch they come from; otherwise what is between them and `time` was never read: the
    /// last one before a jump forward would stay on screen, and after a jump back the window of the newest one would discard
    /// everything new. `readUntil`: how far the tracks `reading` have been read (also without a subtitle there).
    func jumped(to time: Nanoseconds, readUntil: Nanoseconds, reading: Set<UInt64>) {
        lock.withLock {
            decoders = [:]
            pgs = pgs.filter { track, list in
                guard let first = list.first?.time, let last = list.last?.time else { return false }
                return first <= time && time <= (reading.contains(track) ? max(last, readUntil) : last)
            }
        }
    }

    public func reset() {
        lock.withLock { cues = [:]; pgs = [:]; decoders = [:]; vobSub = [:]; pgsErrors = 0; pgsDecoded = 0 }
    }

    /// All text cues of a track visible at the time, joined line by line.
    public func text(at time: Nanoseconds, track: UInt64) -> String? {
        lock.withLock {
            guard let list = cues[track] else { return nil }
            let active = list.prefix(while: { $0.start <= time }).filter { $0.end > time }.map(\.text)
            return active.isEmpty ? nil : active.joined(separator: "\n")
        }
    }

    /// The PGS display set valid at the time (the last one with time <= t; an empty one clears).
    public func pgsDisplaySet(at time: Nanoseconds, track: UInt64) -> PGSDisplaySet? {
        lock.withLock { pgs[track]?.last { $0.time <= time } }
    }

    public struct Statistics: Sendable, Codable {
        public var textCues: Int
        public var pgsDecoded: Int
        public var pgsHeld: Int
        public var pgsErrors: Int
    }

    public var statistics: Statistics {
        lock.withLock {
            Statistics(textCues: cues.values.reduce(0) { $0 + $1.count }, pgsDecoded: pgsDecoded,
                       pgsHeld: pgs.values.reduce(0) { $0 + $1.count }, pgsErrors: pgsErrors)
        }
    }
}
